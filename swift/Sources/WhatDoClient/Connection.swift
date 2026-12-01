import CryptoKit
import Foundation

/// The app's line to a WhatDo server: its OAuth (PKCE, rotating refresh tokens), then the sync socket with the token.
///
/// An actor so that an expired token is refreshed once, however many calls find it expired: refresh tokens rotate,
/// and the server ends the whole connection when a used one comes back.
actor Connection {
  /// Where the session is kept between launches.
  struct Storage: Sendable {
    var load: @Sendable () -> Session?
    var save: @Sendable (Session?) -> Void
  }

  /// A reverse-domain private-use scheme (RFC 8252 §7.1), which the server accepts for native apps.
  static let callbackScheme = "com.junebash.whatdo"
  static let redirectURI = "\(callbackScheme):/oauth"

  private let http: URLSession
  private let storage: Storage
  private let now: @Sendable () -> Date
  private var session: Session?
  private var refreshing: Task<Session, any Error>?

  init(http: URLSession = .shared, storage: Storage, now: @escaping @Sendable () -> Date = { Date() }) {
    self.http = http
    self.storage = storage
    self.now = now
    session = storage.load()
  }

  // MARK: Signing in

  func signIn(to server: URL, authenticate: @Sendable (URL) async throws -> URL) async throws {
    let metadata = try await fetch(
      Metadata.self, URLRequest(url: server.appending(path: ".well-known/oauth-authorization-server")))
    var register = URLRequest(url: metadata.registrationEndpoint)
    register.httpMethod = "POST"
    register.setValue("application/json", forHTTPHeaderField: "Content-Type")
    register.httpBody = try JSONSerialization.data(
      withJSONObject: ["redirect_uris": [Self.redirectURI], "client_name": "WhatDo for Mac"])
    let client = try await fetch(Registration.self, register)

    let verifier = Self.randomToken()
    let state = Self.randomToken()
    var authorize = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false)!
    authorize.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: client.clientId),
      URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
      URLQueryItem(name: "code_challenge", value: Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "state", value: state),
    ]
    let callback = try await authenticate(authorize.url!)
    let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
    guard value("state") == state, let code = value("code") else {
      throw WhatDoError.rejected(value("error_description") ?? "The server didn't approve signing in.")
    }

    let tokens = try await fetch(
      Tokens.self,
      Self.form(
        metadata.tokenEndpoint,
        [
          "grant_type": "authorization_code", "code": code, "client_id": client.clientId,
          "redirect_uri": Self.redirectURI, "code_verifier": verifier,
        ]))
    adopt(
      Session(
        server: server, tokenEndpoint: metadata.tokenEndpoint, revocationEndpoint: metadata.revocationEndpoint,
        clientID: client.clientId, accessToken: tokens.accessToken, refreshToken: tokens.refreshToken,
        expiresAt: now().addingTimeInterval(tokens.expiresIn)))
  }

  /// Ends the server's grant too, so the Mac drops off the PWA's Connected apps.
  func signOut() async {
    if let session, let revoke = session.revocationEndpoint {
      _ = try? await http.data(for: Self.form(revoke, ["token": session.refreshToken]))
    }
    end()
  }

  // MARK: Syncing

  /// Opens the account's sync socket (/api/v1/device-sync) with the access token, refreshing it first when it's about
  /// to expire, or once when the server turns it down.
  func openSync() async throws -> SyncSocket {
    var current = try await freshSession()
    for attempt in 0..<2 {
      var url = URLComponents(url: current.server.appending(path: "api/v1/device-sync"), resolvingAgainstBaseURL: false)!
      url.scheme = url.scheme == "http" ? "ws" : "wss"
      var request = URLRequest(url: url.url!)
      request.setValue("Bearer \(current.accessToken)", forHTTPHeaderField: "Authorization")
      let task = http.webSocketTask(with: request)
      task.maximumMessageSize = 16 << 20
      task.resume()
      do {
        // Answered once the upgrade has gone through, so a refused token shows up here.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
          task.sendPing { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
          }
        }
        return SyncSocket(task)
      } catch {
        task.cancel()
        // Hummingbird answers a refused upgrade with 400. Only the token endpoint decides that the sign-in has
        // ended (refreshing throws signedOut then), so a refusal after a good refresh is just a failed attempt.
        let status = (task.response as? HTTPURLResponse)?.statusCode
        guard attempt == 0, status == 400 || status == 401 else { throw error }
        current = try await refreshed(from: current)
      }
    }
    throw WhatDoError.server("The server refused the sync connection.")
  }

  // MARK: Tokens

  /// The session, its access token refreshed first when it's about to expire.
  func freshSession() async throws -> Session {
    guard let current = session else { throw WhatDoError.signedOut }
    if current.expiresAt < now().addingTimeInterval(60) { return try await refreshed(from: current) }
    return current
  }

  /// The session after `stale`'s refresh token is redeemed: by this call, by one already under way, or by one that
  /// already finished.
  private func refreshed(from stale: Session) async throws -> Session {
    if let refreshing { return try await refreshing.value }
    guard let session else { throw WhatDoError.signedOut }
    if session.refreshToken != stale.refreshToken { return session }
    let task = Task { try await redeem(stale) }
    refreshing = task
    defer { refreshing = nil }
    return try await task.value
  }

  private func redeem(_ stale: Session) async throws -> Session {
    let request = Self.form(
      stale.tokenEndpoint,
      ["grant_type": "refresh_token", "refresh_token": stale.refreshToken, "client_id": stale.clientID])
    let (data, response) = try await http.data(for: request)
    switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
    case 200..<300:
      let tokens = try Self.oauthDecoder.decode(Tokens.self, from: data)
      var renewed = stale
      renewed.accessToken = tokens.accessToken
      renewed.refreshToken = tokens.refreshToken
      renewed.expiresAt = now().addingTimeInterval(tokens.expiresIn)
      return adopt(renewed)
    case 400, 401:
      // Disconnected in the PWA, unused for 90 days, or replayed: only signing in again helps.
      end()
      throw WhatDoError.signedOut
    case let status:
      throw WhatDoError.server("Refreshing the sign-in failed (\(status)).")
    }
  }

  @discardableResult
  private func adopt(_ new: Session) -> Session {
    session = new
    storage.save(new)
    return new
  }

  private func end() {
    session = nil
    storage.save(nil)
  }

  // MARK: Helpers

  private func fetch<T: Decodable>(_: T.Type, _ request: URLRequest) async throws -> T {
    let (data, response) = try await http.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      throw WhatDoError.server("\(request.url?.path() ?? "The server") answered \(status). Is this a WhatDo server?")
    }
    return try Self.oauthDecoder.decode(T.self, from: data)
  }

  private static let oauthDecoder = {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
  }()

  private static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(
      fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&").utf8)
    return request
  }

  private static func randomToken() -> String {
    base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
  }

  private static func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
  }
}

/// A signed-in server and its tokens.
struct Session: Codable, Equatable, Sendable {
  var server: URL
  var tokenEndpoint: URL
  var revocationEndpoint: URL?
  var clientID: String
  var accessToken: String
  var refreshToken: String
  var expiresAt: Date
}

private struct Metadata: Decodable {
  var authorizationEndpoint: URL
  var tokenEndpoint: URL
  var registrationEndpoint: URL
  var revocationEndpoint: URL?
}

private struct Registration: Decodable {
  var clientId: String
}

private struct Tokens: Decodable {
  var accessToken: String
  var refreshToken: String
  var expiresIn: TimeInterval
}
