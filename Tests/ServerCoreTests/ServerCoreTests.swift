import Foundation
import Hummingbird
import HummingbirdTesting
import ServerDatabase
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import ServerCore

@Suite("ServerCore") struct ServerCoreTests {
  // MARK: Fixtures

  private static func uuid(_ n: UInt8) -> UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
  }

  private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

  private static func sampleAction(_ n: UInt8, title: String) -> Action {
    Action(id: ID<Action>(rawValue: uuid(n)), title: title, priority: .high, createdAt: fixedDate)
  }

  /// Print `route` through the shared `syncRouter` into the (uri, method, body)
  /// a raw HTTP request needs — the exact bytes a real client would send.
  private static func httpRequest(for route: SyncRoute) throws -> (
    uri: String, method: HTTPRequest.Method, body: ByteBuffer?
  ) {
    let data = try syncRouter.print(route)
    let uri = "/" + data.path.joined(separator: "/")
    let method = HTTPRequest.Method(rawValue: data.method ?? "GET") ?? .get
    let body = data.body.map { ByteBuffer(data: $0) }
    return (uri, method, body)
  }

  // MARK: /health

  @Test("GET /health responds 200 with a status body") func health() async throws {
    let app = buildApplication(mutationStore: InMemoryMutationStore())
    try await app.test(.router) { client in
      try await client.execute(uri: "/health", method: .get) { response in
        #expect(response.status == .ok)
        let body = try JSONDecoder().decode(
          [String: String].self, from: Data(buffer: response.body))
        #expect(body["status"] == "ok")
      }
    }
  }

  // MARK: /sync/push

  @Test("POST /sync/push persists mutations through the MutationStore and accepts them")
  func pushAcceptsMutations() async throws {
    let store = InMemoryMutationStore()
    let app = buildApplication(mutationStore: store)

    let action = Self.sampleAction(1, title: "Buy milk")
    let mutation = Mutation.create(
      action, id: ID<Mutation>(rawValue: Self.uuid(11)), timestamp: Self.fixedDate)
    let request = try Self.httpRequest(for: .push(PushRequest(mutations: [mutation])))

    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PushResponse.self, from: Data(buffer: response.body))
        #expect(decoded.accepted == [mutation.id])
        #expect(decoded.rejected.isEmpty)
        #expect(decoded.cursor.lastSequence == 1)
      }
    }

    let materialized = try await store.materializedAction(id: action.id)
    #expect(materialized?.title == "Buy milk")
  }

  @Test("POST /sync/push orders a whole batch and returns the batch's top cursor")
  func pushOrdersBatchAndReturnsCursor() async throws {
    let store = InMemoryMutationStore()
    let app = buildApplication(mutationStore: store)

    let first = Self.sampleAction(3, title: "First")
    let second = Self.sampleAction(4, title: "Second")
    let mutations = [
      Mutation.create(first, id: ID<Mutation>(rawValue: Self.uuid(13)), timestamp: Self.fixedDate),
      Mutation.create(second, id: ID<Mutation>(rawValue: Self.uuid(14)), timestamp: Self.fixedDate),
    ]
    let request = try Self.httpRequest(for: .push(PushRequest(mutations: mutations)))

    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PushResponse.self, from: Data(buffer: response.body))
        #expect(decoded.accepted == mutations.map(\.id))
        #expect(decoded.rejected.isEmpty)
        // Two mutations ordered into an empty log get sequences 1 and 2; the
        // returned cursor is the batch's top so the client can advance past both.
        #expect(decoded.cursor.lastSequence == 2)
      }
    }
  }

  // MARK: /sync/pull

  @Test("POST /sync/pull returns the ordered log tail and an advanced cursor")
  func pullReturnsOrderedTail() async throws {
    let store = InMemoryMutationStore()
    let action = Self.sampleAction(2, title: "Walk the dog")
    let appended = try await store.append(
      .create(action, id: ID<Mutation>(rawValue: Self.uuid(12)), timestamp: Self.fixedDate))
    let app = buildApplication(mutationStore: store)

    let request = try Self.httpRequest(for: .pull(PullRequest(cursor: .initial)))

    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PullResponse.self, from: Data(buffer: response.body))
        #expect(decoded.mutations.map(\.id) == [appended.id])
        #expect(decoded.cursor.lastSequence == appended.sequence)
      }
    }
  }
}
