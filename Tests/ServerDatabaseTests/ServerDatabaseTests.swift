import Dependencies
import Foundation
import Logging
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import ServerDatabase

@Suite("ServerDatabase") struct ServerDatabaseTests {
  // MARK: Configuration parsing

  @Test("Parses a full postgres:// URL into a client configuration") func parsesURL() throws {
    let config = try PostgresDatabase.configuration(
      from: "postgres://user:secret@db.example.com:6543/whatdo")
    #expect(config.host == "db.example.com")
    #expect(config.port == 6543)
  }

  @Test("Rejects a URL without a host") func rejectsBadURL() {
    #expect(throws: PostgresDatabaseError.self) {
      _ = try PostgresDatabase.configuration(from: "not-a-url")
    }
  }

  // MARK: In-memory store — append & ordering

  @Test("append assigns a monotonic server sequence") func appendAssignsSequence() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let first = try await store.append(.create(Self.action(title: "one")))
      let second = try await store.append(.create(Self.action(title: "two")))
      #expect(first.sequence == 1)
      #expect(second.sequence == 2)
    }
  }

  @Test("re-appending the same mutation id is idempotent") func appendIsIdempotent() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let mutation = Mutation.create(Self.action(title: "one"))
      let first = try await store.append(mutation)
      let again = try await store.append(mutation)
      #expect(first == again)
      let all = try await store.mutations(since: .initial)
      #expect(all.count == 1)
    }
  }

  @Test("mutations(since:) returns only entries after the cursor, in order") func readsSinceCursor()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      _ = try await store.append(.create(Self.action(title: "one")))
      let second = try await store.append(.create(Self.action(title: "two")))
      let third = try await store.append(.create(Self.action(title: "three")))

      let tail = try await store.mutations(since: PullCursor(lastSequence: second.sequence))
      #expect(tail.map(\.sequence) == [third.sequence])
    }
  }

  // MARK: In-memory store — materialization

  @Test("materialized state reflects create, set-fields, and tombstone") func materializes()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.action(title: "keep")
      let doomed = Self.action(title: "kill")

      _ = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(.setActionFields(live.id, [.title("kept"), .priority(.high)]))
      _ = try await store.append(.deleteAction(doomed.id))

      let actions = try await store.materializedActions()
      #expect(actions.count == 1)
      #expect(actions.first?.title == "kept")
      #expect(actions.first?.priority == .high)

      let fetched = try await store.materializedAction(id: live.id)
      #expect(fetched?.title == "kept")
      #expect(try await store.materializedAction(id: doomed.id) == nil)
    }
  }

  // MARK: Postgres integration (opt-in)

  /// Runs the real Postgres path end-to-end. Gated behind `WHATDO_POSTGRES_TESTS`
  /// so the default `swift test` needs no database. Bring one up with
  /// `just db-up && just db-migrate`, then run:
  ///
  ///     WHATDO_POSTGRES_TESTS=1 swift test --filter postgresRoundTrip
  @Test(
    "Postgres: migrate, append, and read back a mutation",
    .enabled(if: ProcessInfo.processInfo.environment["WHATDO_POSTGRES_TESTS"] == "1"))
  func postgresRoundTrip() async throws {
    let logger = Logger(label: "whatdo.tests.serverdatabase")
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Date(timeIntervalSince1970: 0))
    } operation: {
      try await PostgresDatabase.withClient(configuration: configuration, logger: logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: logger)
        let store = PostgresMutationStore(client: client, logger: logger)

        let action = Self.action(title: "round-trip \(UUID())", priority: .medium)
        let created = try await store.append(.create(action))
        #expect(created.sequence != nil)

        let tail = try await store.mutations(
          since: PullCursor(lastSequence: created.sequence.map { $0 - 1 }))
        let readBack = try #require(tail.first { $0.id == created.id })
        #expect(readBack.sequence == created.sequence)
        #expect(readBack.entityID == action.id.rawValue)

        let materialized = try #require(try await store.materializedAction(id: action.id))
        #expect(materialized.title == action.title)
        #expect(materialized.priority == .medium)

        _ = try await store.append(.deleteAction(action.id))
        #expect(try await store.materializedAction(id: action.id) == nil)
      }
    }
  }

  // MARK: Helpers

  /// Run `operation` with deterministic id/clock dependencies so the domain
  /// constructors (which mint ids and timestamps through swift-dependencies) are
  /// safe to call from a test context.
  static func withFrozenClock<T>(_ operation: () async throws -> T) async rethrows -> T {
    try await withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Date(timeIntervalSince1970: 0))
    } operation: {
      try await operation()
    }
  }

  static func action(title: String, priority: Priority = .none) -> Action {
    Action(id: .generate(), title: title, priority: priority)
  }
}
