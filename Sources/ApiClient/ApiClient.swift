// ApiClient
//
// A `swift-dependencies` client that talks to the server exclusively through
// the shared `SharedAPI.syncRouter` (PRD §8.12) — neither this module nor its
// callers hand-write a URL. `push`/`pull` mirror the two `SyncRoute` cases;
// the live implementation prints a route through the router into a
// `URLRequestData`, layers on the configured base URL, and sends it with
// `URLSession`. ``ApiClientError`` keeps a transport failure (never reached
// the server) distinct from an application-level one (the server answered,
// but rejected the request or sent an undecodable body) so callers — and
// SyncEngine's tests — can react to each differently.

import Dependencies
import Foundation
import SharedAPI
import SharedMutations
import SharedUtilities
import URLRouting

/// Errors an ``ApiClient`` call can throw.
///
/// Distinct from a per-mutation reject: a push that the server accepts but
/// partially refuses still returns a *successful* ``SharedAPI/PushResponse``
/// with entries in `rejected` — that is data, not an ``ApiClientError``. These
/// cases cover the request never getting a well-formed answer at all.
public enum ApiClientError: Error, Sendable, Equatable {
  /// The request never reached (or never got an answer from) the server:
  /// a `URLSession` transport failure such as no connection, DNS failure,
  /// TLS error, or timeout.
  case transport(String)

  /// The route couldn't be turned into a well-formed `URLRequest` — a
  /// configuration problem (e.g. a malformed base URL), not a network
  /// condition.
  case malformedRequest

  /// The server answered, but with a non-2xx HTTP status: it rejected the
  /// request outright (bad request, server error, ...) rather than
  /// processing it. Carries the status and the raw response body for
  /// diagnostics.
  case server(status: Int, body: String)

  /// The server answered with a success status, but the body didn't decode
  /// as the expected response DTO.
  case decoding(String)
}

/// Talks to the WhatDo sync API. Every operation goes through the shared
/// `SharedAPI.syncRouter`, so a route this client prints is guaranteed to be
/// one the server's `ServerCore.SyncEndpoints` can parse.
public struct ApiClient: Sendable {
  /// `POST /sync/push` — upload a batch of locally-minted mutations and learn
  /// which the server accepted (and totally-ordered) versus rejected.
  public var push: @Sendable (_ mutations: [Mutation]) async throws -> PushResponse

  /// `POST /sync/pull` — read the ordered log after `since`, the client's
  /// current ``SharedMutations/PullCursor``.
  public var pull: @Sendable (_ since: PullCursor) async throws -> PullResponse

  public init(
    push: @escaping @Sendable ([Mutation]) async throws -> PushResponse,
    pull: @escaping @Sendable (PullCursor) async throws -> PullResponse
  ) {
    self.push = push
    self.pull = pull
  }
}

// MARK: - Live implementation

extension ApiClient {
  /// The server the live client talks to unless a call site overrides it:
  /// `API_BASE_URL` if set, otherwise the same `127.0.0.1:8080` default the
  /// `server` executable itself binds to (see `Sources/server/main.swift`).
  public static var defaultBaseURL: URL {
    if let raw = ProcessInfo.processInfo.environment["API_BASE_URL"], let url = URL(string: raw) {
      return url
    }
    var components = URLComponents()
    components.scheme = "http"
    components.host = "127.0.0.1"
    components.port = 8080
    return components.url ?? URL(fileURLWithPath: "/")
  }

  /// A live client backed by `URLSession`, printing every request through
  /// ``SharedAPI/syncRouter`` and decoding responses with
  /// `JSONDecoder.whatDo`.
  public static func live(baseURL: URL = defaultBaseURL, session: URLSession = .shared) -> ApiClient
  {
    ApiClient(
      push: { mutations in
        let request = try urlRequest(
          for: .push(PushRequest(mutations: mutations)),
          baseURL: baseURL
        )
        return try await send(request, session: session, decoding: PushResponse.self)
      },
      pull: { cursor in
        let request = try urlRequest(for: .pull(PullRequest(cursor: cursor)), baseURL: baseURL)
        return try await send(request, session: session, decoding: PullResponse.self)
      }
    )
  }

  /// Print `route` through ``SharedAPI/syncRouter`` and layer on `baseURL`'s
  /// scheme/host/port — the router only knows the path/method/body, since a
  /// `SyncRoute` carries no notion of which server it targets.
  private static func urlRequest(for route: SyncRoute, baseURL: URL) throws -> URLRequest {
    var data: URLRequestData
    do { data = try syncRouter.print(route) } catch { throw ApiClientError.malformedRequest }
    guard let baseComponents = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
      throw ApiClientError.malformedRequest
    }
    data.scheme = baseComponents.scheme
    data.host = baseComponents.host
    data.port = baseComponents.port
    guard var request = URLRequest(data: data) else { throw ApiClientError.malformedRequest }
    request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
    return request
  }

  /// Send `request`, distinguishing a transport failure from a non-2xx
  /// (application-level reject) from a decoding failure, per
  /// ``ApiClientError``.
  private static func send<Response: Decodable>(
    _ request: URLRequest,
    session: URLSession,
    decoding: Response.Type
  ) async throws -> Response {
    let data: Data
    let response: URLResponse
    do { (data, response) = try await session.data(for: request) } catch {
      throw ApiClientError.transport(error.localizedDescription)
    }
    guard let httpResponse = response as? HTTPURLResponse else {
      throw ApiClientError.transport("Received a non-HTTP response.")
    }
    guard (200..<300).contains(httpResponse.statusCode) else {
      throw ApiClientError.server(
        status: httpResponse.statusCode,
        body: String(decoding: data, as: UTF8.self)
      )
    }
    do { return try JSONDecoder.whatDo.decode(Response.self, from: data) } catch {
      throw ApiClientError.decoding(String(describing: error))
    }
  }
}

// MARK: - Mock implementation

extension ApiClient {
  /// A deterministic in-memory client for `SyncEngine` (and other callers')
  /// tests: no networking, canned responses supplied up front, and every call
  /// recorded so a test can assert on what was sent.
  ///
  /// `pushResponses`/`pullResponses` are consumed in order, one per call;
  /// exhausting a queue throws ``ApiClientError/transport(_:)`` rather than
  /// crashing, so a test that calls one extra time gets a clear failure.
  public static func mock(
    pushResponses: [Result<PushResponse, ApiClientError>] = [],
    pullResponses: [Result<PullResponse, ApiClientError>] = [],
    onPush: (@Sendable ([Mutation]) -> Void)? = nil,
    onPull: (@Sendable (PullCursor) -> Void)? = nil
  ) -> ApiClient {
    let pushResponses = LockIsolated(pushResponses)
    let pullResponses = LockIsolated(pullResponses)
    return ApiClient(
      push: { mutations in
        onPush?(mutations)
        guard
          let result = pushResponses.withValue({ queue -> Result<PushResponse, ApiClientError>? in
            guard !queue.isEmpty else { return nil }
            return queue.removeFirst()
          })
        else { throw ApiClientError.transport("Mock ApiClient: no push response queued.") }
        return try result.get()
      },
      pull: { cursor in
        onPull?(cursor)
        guard
          let result = pullResponses.withValue({ queue -> Result<PullResponse, ApiClientError>? in
            guard !queue.isEmpty else { return nil }
            return queue.removeFirst()
          })
        else { throw ApiClientError.transport("Mock ApiClient: no pull response queued.") }
        return try result.get()
      }
    )
  }
}

// MARK: - Dependency registration

extension ApiClient: DependencyKey {
  public static var liveValue: ApiClient { .live() }

  /// Fails loudly (rather than hitting the network) if a test exercises the
  /// dependency without overriding it with ``mock(pushResponses:pullResponses:onPush:onPull:)``.
  public static var testValue: ApiClient {
    ApiClient(push: unimplemented("ApiClient.push"), pull: unimplemented("ApiClient.pull"))
  }
}

extension DependencyValues {
  public var apiClient: ApiClient {
    get { self[ApiClient.self] }
    set { self[ApiClient.self] = newValue }
  }
}
