import Dependencies
import Foundation
import Hummingbird
import HummingbirdTesting
import ServerCore
import ServerDatabase
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import ApiClient

@Suite("ApiClient") struct ApiClientTests {
  // MARK: Fixtures

  private static func uuid(_ n: UInt8) -> UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
  }

  private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

  private static func sampleAction(_ n: UInt8, title: String) -> Action {
    Action(
      id: EntityID<Action>(rawValue: uuid(n)),
      title: title,
      priority: .high,
      createdAt: fixedDate
    )
  }

  private static func baseURL(port: Int?) throws -> URL {
    let port = try #require(port)
    var components = URLComponents()
    components.scheme = "http"
    components.host = "localhost"
    components.port = port
    return try #require(components.url)
  }

  // MARK: Live — round-trips against a running server

  /// JB-263 "Done when": the live client round-trips push/pull against a
  /// running server. `app.test(.live)` binds a real socket, so this proves
  /// the client actually goes through `URLSession` and HTTP — not an
  /// in-process shortcut.
  @Test("live client pushes a mutation and pulls it back from a running server")
  func liveClientRoundTripsPushAndPull() async throws {
    let store = InMemoryMutationStore()
    let app = buildApplication(mutationStore: store)

    try await app.test(.live) { testClient in
      let apiClient = ApiClient.live(baseURL: try Self.baseURL(port: testClient.port))

      let action = Self.sampleAction(1, title: "Buy milk")
      let mutation = Mutation.create(
        action,
        id: EntityID<Mutation>(rawValue: Self.uuid(11)),
        timestamp: Self.fixedDate
      )

      let pushResponse = try await apiClient.push([mutation])
      #expect(pushResponse.accepted == [mutation.id])
      #expect(pushResponse.rejected.isEmpty)
      #expect(pushResponse.cursor.lastSequence == 1)

      let pullResponse = try await apiClient.pull(.initial)
      #expect(pullResponse.mutations.map(\.id) == [mutation.id])
      #expect(pullResponse.mutations.first?.sequence == 1)
      #expect(pullResponse.cursor.lastSequence == 1)

      // Pulling again from the advanced cursor returns nothing new.
      let emptyPull = try await apiClient.pull(pullResponse.cursor)
      #expect(emptyPull.mutations.isEmpty)
    }
  }

  @Test("live client surfaces the server's per-mutation reject, not a thrown error")
  func liveClientSurfacesRejectionsAsData() async throws {
    let store = InMemoryMutationStore()
    let app = buildApplication(mutationStore: store)

    try await app.test(.live) { testClient in
      let apiClient = ApiClient.live(baseURL: try Self.baseURL(port: testClient.port))

      let ghostID = EntityID<Action>(rawValue: Self.uuid(99))
      let ghostRename = Mutation.setActionFields(
        ghostID,
        [.title("A ghost")],
        id: EntityID<Mutation>(rawValue: Self.uuid(17)),
        timestamp: Self.fixedDate
      )

      // A push that the server *answers* (200) but partially refuses is not
      // an ApiClientError — it's a successful response with `rejected` data.
      let pushResponse = try await apiClient.push([ghostRename])
      #expect(pushResponse.accepted.isEmpty)
      #expect(
        pushResponse.rejected == [RejectedMutation(id: ghostRename.id, reason: .unknownEntity)]
      )
    }
  }

  @Test("live client throws a transport error when the server is unreachable")
  func liveClientThrowsTransportErrorWhenUnreachable() async throws {
    // Nothing is listening on this port — the connection itself should fail
    // before any HTTP status comes back.
    var components = URLComponents()
    components.scheme = "http"
    components.host = "127.0.0.1"
    components.port = 1
    let baseURL = try #require(components.url)
    let apiClient = ApiClient.live(
      baseURL: baseURL,
      session: URLSession(
        configuration: {
          let configuration = URLSessionConfiguration.ephemeral
          configuration.timeoutIntervalForRequest = 2
          configuration.timeoutIntervalForResource = 2
          return configuration
        }()
      )
    )

    await #expect(throws: ApiClientError.self) { try await apiClient.pull(.initial) }
  }

  @Test("live client surfaces a non-2xx response as an application-level server error")
  func liveClientSurfacesNonSuccessStatusAsServerError() async throws {
    // A minimal Hummingbird app that always rejects, distinct from a real
    // sync endpoint — proves ApiClient distinguishes "the server answered but
    // refused the request outright" from a transport failure or a decoded
    // PushResponse.rejected entry.
    let router = Router(context: BasicRequestContext.self)
    router.post("sync/push") { _, _ -> Response in
      throw HTTPError(.internalServerError, message: "nope")
    }
    let app = Application(router: router)

    try await app.test(.live) { testClient in
      let apiClient = ApiClient.live(baseURL: try Self.baseURL(port: testClient.port))
      let mutation = Mutation.create(
        Self.sampleAction(2, title: "Whatever"),
        id: EntityID<Mutation>(rawValue: Self.uuid(12)),
        timestamp: Self.fixedDate
      )

      await #expect(throws: ApiClientError.self) { try await apiClient.push([mutation]) }

      do {
        _ = try await apiClient.push([mutation])
        Issue.record("Expected ApiClient.push to throw.")
      } catch ApiClientError.server(let status, _) { #expect(status == 500) } catch {
        Issue.record("Expected .server, got \(error)")
      }
    }
  }

  // MARK: Mock — deterministic, no networking

  @Test("mock client returns queued responses in order and records calls")
  func mockClientReturnsQueuedResponsesInOrder() async throws {
    let action = Self.sampleAction(3, title: "Walk the dog")
    let mutation = Mutation.create(
      action,
      id: EntityID<Mutation>(rawValue: Self.uuid(13)),
      timestamp: Self.fixedDate
    )
    let firstPush = PushResponse(
      accepted: [mutation.id],
      rejected: [],
      cursor: PullCursor(lastSequence: 1)
    )
    let firstPull = PullResponse(mutations: [mutation], cursor: PullCursor(lastSequence: 1))

    let pushedBatches = LockIsolated<[[Mutation]]>([])
    let pulledCursors = LockIsolated<[PullCursor]>([])

    let apiClient = ApiClient.mock(
      pushResponses: [.success(firstPush)],
      pullResponses: [.success(firstPull)],
      onPush: { batch in pushedBatches.withValue { $0.append(batch) } },
      onPull: { cursor in pulledCursors.withValue { $0.append(cursor) } }
    )

    let pushResponse = try await apiClient.push([mutation])
    #expect(pushResponse == firstPush)

    let pullResponse = try await apiClient.pull(.initial)
    #expect(pullResponse == firstPull)

    #expect(pushedBatches.value == [[mutation]])
    #expect(pulledCursors.value == [.initial])
  }

  @Test("mock client replays a queued ApiClientError") func mockClientReplaysQueuedError()
    async throws
  {
    let apiClient = ApiClient.mock(pushResponses: [.failure(.transport("offline"))])

    await #expect(throws: ApiClientError.transport("offline")) { try await apiClient.push([]) }
  }

  @Test("mock client throws a transport error when its response queue is exhausted")
  func mockClientThrowsWhenQueueExhausted() async throws {
    let apiClient = ApiClient.mock()

    await #expect(throws: ApiClientError.self) { try await apiClient.pull(.initial) }
  }
}
