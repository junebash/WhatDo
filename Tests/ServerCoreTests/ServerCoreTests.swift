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
    Action(
      id: EntityID<Action>(rawValue: uuid(n)),
      title: title,
      priority: .high,
      createdAt: fixedDate
    )
  }

  /// Print `route` through the shared `syncRouter` into the (uri, method, body)
  /// a raw HTTP request needs — the exact bytes a real client would send.
  private static func httpRequest(
    for route: SyncRoute
  ) throws -> (uri: String, method: HTTPRequest.Method, body: ByteBuffer?) {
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
          [String: String].self,
          from: Data(buffer: response.body)
        )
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
      action,
      id: EntityID<Mutation>(rawValue: Self.uuid(11)),
      timestamp: Self.fixedDate
    )
    let request = try Self.httpRequest(for: .push(PushRequest(mutations: [mutation])))

    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PushResponse.self,
          from: Data(buffer: response.body)
        )
        #expect(decoded.accepted == [mutation.id])
        #expect(decoded.rejected.isEmpty)
        #expect(decoded.cursor.lastSequence == 1)
      }
    }

    let materialized = try await store.materializedAction(id: action.id)
    #expect(materialized?.title == "Buy milk")
  }

  @Test("Storage outages return a retryable error without acknowledging mutations")
  func pushStorageFailure() async throws {
    let app = buildApplication(mutationStore: UnavailableStore())
    let mutation = Mutation.create(
      Self.sampleAction(1, title: "Keep pending"),
      id: EntityID<Mutation>(rawValue: Self.uuid(11)),
      timestamp: Self.fixedDate
    )
    let request = try Self.httpRequest(for: .push(PushRequest(mutations: [mutation])))
    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .serviceUnavailable)
        #expect(!String(buffer: response.body).contains("accepted"))
      }
    }
  }

  @Test("POST /sync/push orders a whole batch and returns the batch's top cursor")
  func pushOrdersBatchAndReturnsCursor() async throws {
    let store = InMemoryMutationStore()
    let app = buildApplication(mutationStore: store)

    let first = Self.sampleAction(3, title: "First")
    let second = Self.sampleAction(4, title: "Second")
    let mutations = [
      Mutation.create(
        first,
        id: EntityID<Mutation>(rawValue: Self.uuid(13)),
        timestamp: Self.fixedDate
      ),
      Mutation.create(
        second,
        id: EntityID<Mutation>(rawValue: Self.uuid(14)),
        timestamp: Self.fixedDate
      ),
    ]
    let request = try Self.httpRequest(for: .push(PushRequest(mutations: mutations)))

    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PushResponse.self,
          from: Data(buffer: response.body)
        )
        #expect(decoded.accepted == mutations.map(\.id))
        #expect(decoded.rejected.isEmpty)
        // Two mutations ordered into an empty log get sequences 1 and 2; the
        // returned cursor is the batch's top so the client can advance past both.
        #expect(decoded.cursor.lastSequence == 2)
      }
    }
  }

  /// JB-260 "Done when": a push containing an invalid mutation (here, a
  /// `setFields` against an action the server never saw a `create` for) comes
  /// back with that mutation as rejected and a human-readable reason, the rest
  /// of the batch still accepted, and the server's materialized state stays
  /// consistent — no ghost row for the unknown entity.
  @Test(
    "POST /sync/push rejects a mutation referencing an unknown entity, without corrupting state"
  ) func pushRejectsUnknownEntityReference() async throws {
    let store = InMemoryMutationStore()
    let app = buildApplication(mutationStore: store)

    let known = Self.sampleAction(5, title: "Known action")
    let create = Mutation.create(
      known,
      id: EntityID<Mutation>(rawValue: Self.uuid(15)),
      timestamp: Self.fixedDate
    )
    let validRename = Mutation.setActionFields(
      known.id,
      [.title("Known action, renamed")],
      id: EntityID<Mutation>(rawValue: Self.uuid(16)),
      timestamp: Self.fixedDate
    )
    let ghostID = EntityID<Action>(rawValue: Self.uuid(99))
    let ghostRename = Mutation.setActionFields(
      ghostID,
      [.title("A ghost")],
      id: EntityID<Mutation>(rawValue: Self.uuid(17)),
      timestamp: Self.fixedDate
    )
    let request = try Self.httpRequest(
      for: .push(PushRequest(mutations: [create, validRename, ghostRename]))
    )

    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PushResponse.self,
          from: Data(buffer: response.body)
        )
        #expect(decoded.accepted == [create.id, validRename.id])
        #expect(decoded.rejected == [RejectedMutation(id: ghostRename.id, reason: .unknownEntity)])
        // The rejected mutation didn't consume a sequence: the two accepted
        // mutations still land at 1 and 2.
        #expect(decoded.cursor.lastSequence == 2)
      }
    }

    // State stayed consistent: the known action got the valid rename, and the
    // rejected mutation never created a row (or any state) for the ghost id.
    let renamed = try await store.materializedAction(id: known.id)
    #expect(renamed?.title == "Known action, renamed")
    #expect(try await store.materializedAction(id: ghostID) == nil)
    let log = try await store.mutations(since: .initial)
    #expect(log.map(\.id) == [create.id, validRename.id])
  }

  // MARK: /sync/pull

  @Test("POST /sync/pull returns the ordered log tail and an advanced cursor")
  func pullReturnsOrderedTail() async throws {
    let store = InMemoryMutationStore()
    let action = Self.sampleAction(2, title: "Walk the dog")
    let appended = try await store.append(
      .create(action, id: EntityID<Mutation>(rawValue: Self.uuid(12)), timestamp: Self.fixedDate)
    )
    let app = buildApplication(mutationStore: store)

    let request = try Self.httpRequest(for: .pull(PullRequest(cursor: .initial)))

    try await app.test(.router) { client in
      try await client.execute(uri: request.uri, method: request.method, body: request.body) {
        response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PullResponse.self,
          from: Data(buffer: response.body)
        )
        #expect(decoded.mutations.map(\.id) == [appended.id])
        #expect(decoded.cursor.lastSequence == appended.sequence)
      }
    }
  }

  /// JB-259 "Done when": a client that pushed N mutations and a second client
  /// that pulls from cursor 0 receive the same ordered log.
  ///
  /// N deliberately exceeds ``ServerDatabase/mutationPullPageSize`` so the
  /// "second client" must loop the pull — each request bounded to at most a
  /// page — until it has caught the whole tail, proving both the ordering and
  /// the page bound end to end over HTTP.
  @Test("POST /sync/pull, looped from cursor 0, reassembles the exact ordered log a client pushed")
  func pullFromZeroReassemblesPushedLog() async throws {
    let store = InMemoryMutationStore()
    let app = buildApplication(mutationStore: store)

    let mutationCount = mutationPullPageSize + 37
    let mutations = (0..<mutationCount).map { n in
      Mutation.create(
        Self.sampleAction(1, title: "action \(n)"),
        id: EntityID<Mutation>(rawValue: UUID()),
        timestamp: Self.fixedDate
      )
    }
    let pushRequest = try Self.httpRequest(for: .push(PushRequest(mutations: mutations)))

    try await app.test(.router) { client in
      // First client: push the whole batch in one request.
      try await client.execute(
        uri: pushRequest.uri,
        method: pushRequest.method,
        body: pushRequest.body
      ) { response in
        #expect(response.status == .ok)
        let decoded = try JSONDecoder.whatDo.decode(
          PushResponse.self,
          from: Data(buffer: response.body)
        )
        #expect(decoded.accepted == mutations.map(\.id))
        #expect(decoded.rejected.isEmpty)
      }

      // Second client: catch up from an empty cursor, looping pages until the
      // tail is reached (a page shorter than the bound).
      var cursor = PullCursor.initial
      var pulled: [Mutation] = []
      var pageCount = 0
      repeat {
        let pullRequest = try Self.httpRequest(for: .pull(PullRequest(cursor: cursor)))
        var page: PullResponse?
        try await client.execute(
          uri: pullRequest.uri,
          method: pullRequest.method,
          body: pullRequest.body
        ) { response in
          #expect(response.status == .ok)
          page = try JSONDecoder.whatDo.decode(PullResponse.self, from: Data(buffer: response.body))
        }
        let decoded = try #require(page)
        #expect(decoded.mutations.count <= mutationPullPageSize)
        pulled.append(contentsOf: decoded.mutations)
        cursor = decoded.cursor
        pageCount += 1
        if decoded.mutations.count < mutationPullPageSize { break }
      } while pageCount < mutationCount  // hard stop against an infinite loop on a bug

      // Every page after the first was bounded exactly at the page size, so
      // reaching the tail took strictly more than one pull.
      #expect(pageCount > 1)
      #expect(pulled.map(\.id) == mutations.map(\.id))
      #expect(pulled.map(\.sequence) == Array(1...mutationCount))
      #expect(cursor.lastSequence == mutationCount)
    }
  }
}

private struct UnavailableStore: MutationStore {
  struct Offline: Error {}
  func append(_ mutation: Mutation) async throws -> Mutation { throw Offline() }
  func appendBatch(_ mutations: [Mutation]) async throws -> BatchAppendResult { throw Offline() }
  func mutations(since cursor: PullCursor) async throws -> [Mutation] { throw Offline() }
  func materializedActions() async throws -> [Action] { throw Offline() }
  func materializedAction(id: EntityID<Action>) async throws -> Action? { throw Offline() }
  func materializedProjects() async throws -> [Project] { throw Offline() }
  func materializedProject(id: EntityID<Project>) async throws -> Project? { throw Offline() }
  func materializedAreas() async throws -> [Area] { throw Offline() }
  func materializedArea(id: EntityID<Area>) async throws -> Area? { throw Offline() }
}
