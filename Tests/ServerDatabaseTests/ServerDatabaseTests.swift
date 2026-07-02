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

  // MARK: In-memory store — project/area push → order → materialize → pull (JB-274)

  /// The project analogue of ``materializes()``: push a create, a field write,
  /// and a tombstone through the ordered log, then confirm the materialized
  /// projection and a pull of the tail agree.
  @Test("project mutations push, order, materialize, and pull round-trip")
  func materializesProjects() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.project(title: "keep")
      let doomed = Self.project(title: "kill")

      let created = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(
        .setProjectFields(live.id, [.projectTitle("kept"), .projectStatus(.active)]))
      _ = try await store.append(.deleteProject(doomed.id))

      let projects = try await store.materializedProjects()
      #expect(projects.count == 1)
      #expect(projects.first?.title == "kept")
      #expect(projects.first?.status == .active)

      let fetched = try await store.materializedProject(id: live.id)
      #expect(fetched?.title == "kept")
      #expect(try await store.materializedProject(id: doomed.id) == nil)

      // Pull: the ordered tail replays into the same projection the running
      // fold already produced.
      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 }))
      #expect(try await store.materializedProjects() == WorldState.materialize(tail).liveProjects)
    }
  }

  /// The area analogue of ``materializes()``, mirroring
  /// ``materializesProjects()``.
  @Test("area mutations push, order, materialize, and pull round-trip") func materializesAreas()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.area(title: "keep")
      let doomed = Self.area(title: "kill")

      let created = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(
        .setAreaFields(live.id, [.areaTitle("kept"), .areaStatus(.onHold)]))
      _ = try await store.append(.deleteArea(doomed.id))

      let areas = try await store.materializedAreas()
      #expect(areas.count == 1)
      #expect(areas.first?.title == "kept")
      #expect(areas.first?.status == .onHold)

      let fetched = try await store.materializedArea(id: live.id)
      #expect(fetched?.title == "kept")
      #expect(try await store.materializedArea(id: doomed.id) == nil)

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 }))
      #expect(try await store.materializedAreas() == WorldState.materialize(tail).liveAreas)
    }
  }

  /// JB-260's reject path extended to the new kinds: a write against a
  /// tombstoned project (or area) is refused rather than silently applied —
  /// ``InMemoryMutationStore``'s `targetStatus(of:)` must consult the
  /// project/area tombstone sets, not just the action ones.
  @Test("appendBatch rejects a write against a tombstoned project or area")
  func appendBatchRejectsTombstonedProjectAndArea() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "doomed project")
      let area = Self.area(title: "doomed area")

      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(area, id: Self.mutationID(2)))
      _ = try await store.append(.deleteProject(project.id, id: Self.mutationID(3)))
      _ = try await store.append(.deleteArea(area.id, id: Self.mutationID(4)))

      let staleProjectRename = Mutation.setProjectFields(
        project.id, [.projectTitle("too late")], id: Self.mutationID(5))
      let staleAreaRename = Mutation.setAreaFields(
        area.id, [.areaTitle("too late")], id: Self.mutationID(6))

      let result = try await store.appendBatch([staleProjectRename, staleAreaRename])
      #expect(
        result.rejected == [
          RejectedAppend(id: staleProjectRename.id, reason: .tombstonedReference),
          RejectedAppend(id: staleAreaRename.id, reason: .tombstonedReference),
        ])
      #expect(try await store.materializedProject(id: project.id) == nil)
      #expect(try await store.materializedArea(id: area.id) == nil)
    }
  }

  /// A `setFields`/`delete` against a project or area the server never saw a
  /// `create` for is rejected — the create/delete-lifecycle analogue of
  /// ``appendBatchRejectsUnknownEntity()`` for the new kinds.
  @Test("appendBatch rejects a write against an unknown project or area")
  func appendBatchRejectsUnknownProjectAndArea() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let unknownProjectID = ID<Project>(rawValue: UUID())
      let unknownAreaID = ID<Area>(rawValue: UUID())

      let badProjectRename = Mutation.setProjectFields(
        unknownProjectID, [.projectTitle("ghost")], id: Self.mutationID(1))
      let badAreaRename = Mutation.setAreaFields(
        unknownAreaID, [.areaTitle("ghost")], id: Self.mutationID(2))

      let result = try await store.appendBatch([badProjectRename, badAreaRename])
      #expect(
        result.rejected == [
          RejectedAppend(id: badProjectRename.id, reason: .unknownEntity),
          RejectedAppend(id: badAreaRename.id, reason: .unknownEntity),
        ])
      #expect(result.accepted.isEmpty)
    }
  }

  /// JB-276: the containment invariant fires at server reconcile too. The store
  /// must evaluate a `setFields` batch against the *materialized* state of its
  /// target — moving a parentless Triage action to To Do without a parent is
  /// refused, while the same move carrying a parent is accepted.
  @Test("appendBatch enforces the §8.4 parent-required-unless-Triage invariant")
  func appendBatchEnforcesContainment() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      // A parentless capture (Triage) is accepted.
      let action = Action(id: .generate(), title: "captured")
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      // Promoting it to To Do without a parent is rejected against the
      // materialized Triage/parentless state.
      let orphanPromote = Mutation.setActionFields(
        action.id, [.status(.toDo)], id: Self.mutationID(2))
      let rejected = try await store.appendBatch([orphanPromote])
      #expect(rejected.rejected == [RejectedAppend(id: orphanPromote.id, reason: .missingParent)])

      // The same promotion carrying a parent in one batch is accepted.
      let filedPromote = Mutation.setActionFields(
        action.id, [.status(.toDo), .parent(.area(ID<Area>(rawValue: UUID())))],
        id: Self.mutationID(3))
      let accepted = try await store.appendBatch([filedPromote])
      #expect(accepted.rejected.isEmpty)
      #expect(try await store.materializedAction(id: action.id)?.status == .toDo)

      // A parentless non-Triage create is refused up front.
      let orphanCreate = Mutation.create(
        Action(id: .generate(), title: "floating", status: .toDo), id: Self.mutationID(4))
      let createResult = try await store.appendBatch([orphanCreate])
      #expect(
        createResult.rejected == [RejectedAppend(id: orphanCreate.id, reason: .missingParent)])
    }
  }

  /// JB-277: the containment-cycle check must run against the *materialized*
  /// projection at each mutation's own turn in the batch, not the state either
  /// device saw when it queued its write. Two reparents that are each
  /// individually fine (both target parentless, top-level projects) close a
  /// loop once the first is folded into `state` ahead of the second — the
  /// concurrent-reconcile case a purely-local check could never catch.
  @Test(
    "appendBatch rejects a reparent that only becomes a cycle once an earlier batch entry lands"
  )
  func appendBatchRejectsConcurrentCycle() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let projectA = Self.project(title: "A")
      let projectB = Self.project(title: "B")
      _ = try await store.append(.create(projectA, id: Self.mutationID(1)))
      _ = try await store.append(.create(projectB, id: Self.mutationID(2)))

      // Reparenting B under A is fine on its own (A is top-level). Reparenting
      // A under B is *also* fine on its own (B was top-level when queued) —
      // but applied right after the first, together they close the loop
      // A -> B -> A.
      let reparentBUnderA = Mutation.setProjectFields(
        projectB.id, [.projectParent(.project(projectA.id))], id: Self.mutationID(3))
      let reparentAUnderB = Mutation.setProjectFields(
        projectA.id, [.projectParent(.project(projectB.id))], id: Self.mutationID(4))

      let result = try await store.appendBatch([reparentBUnderA, reparentAUnderB])
      #expect(result.accepted.map(\.id) == [reparentBUnderA.id])
      #expect(result.rejected == [RejectedAppend(id: reparentAUnderB.id, reason: .cycle)])

      // The rejected reparent never touched the projection: A is still
      // top-level, and B's successful reparent under A stands.
      #expect(try await store.materializedProject(id: projectA.id)?.parent == nil)
      #expect(try await store.materializedProject(id: projectB.id)?.parent == .project(projectA.id))
    }
  }

  /// The single-`append` analogue of ``appendBatchRejectsConcurrentCycle()``:
  /// once a first reparent has actually been ordered and materialized, a
  /// second, independently-pushed mutation that would close a loop against
  /// that new state is rejected the same way `append` rejects any other
  /// containment violation.
  @Test("append rejects a reparent that would create a cycle against already-materialized state")
  func appendRejectsCycleAgainstMaterializedState() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let area1 = Self.area(title: "Ar1")
      let area2 = Self.area(title: "Ar2")
      _ = try await store.append(.create(area1, id: Self.mutationID(1)))
      _ = try await store.append(.create(area2, id: Self.mutationID(2)))
      _ = try await store.append(
        .setAreaFields(area2.id, [.areaParent(area1.id)], id: Self.mutationID(3)))

      // area1 is now area2's parent; parenting area1 under area2 would close
      // the loop.
      let reparent = Mutation.setAreaFields(
        area1.id, [.areaParent(area2.id)], id: Self.mutationID(4))
      await #expect(throws: MutationStoreError.rejected(.cycle)) {
        try await store.append(reparent)
      }
      #expect(try await store.materializedArea(id: area1.id)?.parent == nil)
    }
  }

  @Test("appendBatch orders a whole batch and dedupes ids within it")
  func appendBatchOrdersAndDedupes() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "one")
      let create = Mutation.create(action, id: Self.mutationID(1))
      let rename = Mutation.setActionFields(action.id, [.title("renamed")], id: Self.mutationID(2))

      // The same `create` id appears twice in the batch — the duplicate must not
      // get its own sequence or re-apply.
      let ordered = try await store.appendBatch([create, create, rename])
      #expect(ordered.accepted.map(\.sequence) == [1, 1, 2])
      #expect(ordered.rejected.isEmpty)

      let log = try await store.mutations(since: .initial)
      #expect(log.map(\.id) == [create.id, rename.id])
      #expect(try await store.materializedAction(id: action.id)?.title == "renamed")
    }
  }

  // MARK: Reject path (JB-260)

  /// A `setFields` against an action the server never saw a `create` for is
  /// rejected — and, crucially, a valid mutation elsewhere in the same batch
  /// still lands, so one bad reference can't sink the whole push.
  @Test("appendBatch rejects a setFields against an unknown entity, without sinking the batch")
  func appendBatchRejectsUnknownEntity() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let known = Self.action(title: "known")
      let unknownID = ID<Action>(rawValue: UUID())

      let create = Mutation.create(known, id: Self.mutationID(1))
      let validRename = Mutation.setActionFields(
        known.id, [.title("renamed")], id: Self.mutationID(2))
      let badRename = Mutation.setActionFields(unknownID, [.title("ghost")], id: Self.mutationID(3))

      let result = try await store.appendBatch([create, validRename, badRename])
      #expect(result.accepted.map(\.id) == [create.id, validRename.id])
      #expect(result.rejected == [RejectedAppend(id: badRename.id, reason: .unknownEntity)])

      // The rejected mutation never got a sequence, never touched the log, and
      // never touched materialized state.
      let log = try await store.mutations(since: .initial)
      #expect(log.map(\.id) == [create.id, validRename.id])
      #expect(try await store.materializedAction(id: known.id)?.title == "renamed")
      #expect(try await store.materializedAction(id: unknownID) == nil)
    }
  }

  /// A tombstoned entity is terminal (PRD §8.10): a later write against it is
  /// rejected rather than silently dropped, and the tombstone itself is
  /// unaffected.
  @Test("appendBatch rejects a write against a tombstoned entity")
  func appendBatchRejectsTombstonedReference() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "doomed")

      _ = try await store.append(.create(action, id: Self.mutationID(1)))
      _ = try await store.append(.deleteAction(action.id, id: Self.mutationID(2)))

      let staleRename = Mutation.setActionFields(
        action.id, [.title("too late")], id: Self.mutationID(3))
      let recreate = Mutation.create(Action(id: action.id, title: "reborn"), id: Self.mutationID(4))

      let result = try await store.appendBatch([staleRename, recreate])
      #expect(
        result.rejected == [
          RejectedAppend(id: staleRename.id, reason: .tombstonedReference),
          RejectedAppend(id: recreate.id, reason: .tombstonedReference),
        ])
      #expect(result.accepted.isEmpty)
      #expect(try await store.materializedAction(id: action.id) == nil)
    }
  }

  /// A `setFields` mixing a coefficient write into an action-kind mutation (or
  /// vice versa) is malformed for its target's entity kind — rejected before
  /// it can touch either projection.
  @Test("appendBatch rejects a setFields whose changes don't match its entity kind")
  func appendBatchRejectsMalformedOperation() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "one")
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      let malformed = Mutation.setActionFields(
        action.id, [.coefficient(.high, 2)], id: Self.mutationID(2))

      let result = try await store.appendBatch([malformed])
      #expect(result.rejected == [RejectedAppend(id: malformed.id, reason: .malformedOperation)])
      #expect(try await store.materializedAction(id: action.id)?.title == "one")
    }
  }

  /// A single `append` (not a batch) throws rather than silently applying an
  /// invalid mutation.
  @Test("append throws MutationStoreError.rejected for an invalid mutation")
  func appendThrowsOnRejection() async throws {
    await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let unknownID = ID<Action>(rawValue: UUID())
      let badRename = Mutation.setActionFields(unknownID, [.title("ghost")])

      await #expect(throws: MutationStoreError.rejected(.unknownEntity)) {
        try await store.append(badRename)
      }
    }
  }

  // MARK: Convergence — concurrent / overlapping pushes (JB-258)

  /// Per-field LWW: two concurrent pushes that write *different* fields commute,
  /// so both writes survive regardless of the order the server ordered them in.
  @Test("concurrent writes to different fields both survive, order-independently")
  func concurrentDisjointFieldsConverge() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "orig", priority: .none)
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      // Built up-front (deterministic ids); only the appends race.
      let renameBatch = [
        Mutation.setActionFields(action.id, [.title("renamed")], id: Self.mutationID(2))
      ]
      let repriceBatch = [
        Mutation.setActionFields(action.id, [.priority(.high)], id: Self.mutationID(3))
      ]

      await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { _ = try await store.appendBatch(renameBatch) }
        group.addTask { _ = try await store.appendBatch(repriceBatch) }
        try? await group.waitForAll()
      }

      let materialized = try #require(try await store.materializedAction(id: action.id))
      #expect(materialized.title == "renamed")
      #expect(materialized.priority == .high)

      // Convergence invariant: the persisted projection equals the reference fold
      // of the totally-ordered log, and the log has no duplicate entries.
      let log = try await store.mutations(since: .initial)
      #expect(log.count == 3)
      #expect(try await store.materializedActions() == WorldState.materialize(log).liveActions)
    }
  }

  /// Conflicting writes to the *same* field: many concurrent pushes race to set
  /// the title. The server picks one total order; the highest-sequence writer
  /// wins, and the materialized state matches replaying the log by sequence — the
  /// same deterministic result every observer sees.
  @Test("conflicting same-field writes converge to the highest-sequence writer")
  func concurrentSameFieldConverges() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "orig")
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      let batches = (0..<8).map { i in
        [
          Mutation.setActionFields(
            action.id, [.title("title-\(i)")], id: Self.mutationID(UInt8(10 + i)))
        ]
      }

      await withThrowingTaskGroup(of: Void.self) { group in
        for batch in batches { group.addTask { _ = try await store.appendBatch(batch) } }
        try? await group.waitForAll()
      }

      let log = try await store.mutations(since: .initial)
      // Idempotency / no torn sequences: create + 8 title writes, all distinct.
      #expect(log.count == 9)
      #expect(Set(log.map(\.id)).count == 9)
      #expect(Set(log.compactMap(\.sequence)).count == 9)

      // The winner is the title carried by the highest-sequence setFields.
      let winner = try #require(
        log.filter { if case .setFields = $0.operation { return true } else { return false } }.max {
          ($0.sequence ?? 0) < ($1.sequence ?? 0)
        })
      guard case .setFields(let changes) = winner.operation,
        case .title(let winningTitle) = changes[0]
      else {
        Issue.record("expected a title setFields winner")
        return
      }

      let materialized = try #require(try await store.materializedAction(id: action.id))
      #expect(materialized.title == winningTitle)
      // And the persisted projection matches the reference fold — deterministic
      // given the server's chosen order.
      #expect(try await store.materializedActions() == WorldState.materialize(log).liveActions)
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

  static func project(title: String) -> Project { Project(id: .generate(), title: title) }

  static func area(title: String) -> Area { Area(id: .generate(), title: title) }

  /// A stable, explicit mutation id so concurrent tests don't depend on the order
  /// racing tasks mint ids in.
  static func mutationID(_ n: UInt8) -> ID<Mutation> {
    ID<Mutation>(rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n)))
  }
}

/// Opt-in tests that hit a real Postgres. Gated behind `WHATDO_POSTGRES_TESTS`
/// so the default `swift test` needs no database. Bring one up with
/// `just db-up && just db-migrate`, then run:
///
///     WHATDO_POSTGRES_TESTS=1 swift test --filter Postgres
///
/// `.serialized`: these share one database (and run their own `migrate`), so they
/// must not run concurrently with each other — only the concurrency *inside* a
/// test (racing `appendBatch` calls) is under test.
@Suite(
  "ServerDatabase Postgres (opt-in)", .serialized,
  .enabled(if: ProcessInfo.processInfo.environment["WHATDO_POSTGRES_TESTS"] == "1"))
struct ServerDatabasePostgresTests {
  private static let logger = Logger(label: "whatdo.tests.serverdatabase")

  @Test("Postgres: migrate, append, and read back a mutation") func roundTrip() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Random action id so the test re-runs against a dirty DB (a fixed id
        // would stay terminally tombstoned after the first run).
        let action = Action(
          id: ID<Action>(rawValue: UUID()), title: "round-trip \(UUID())", priority: .medium)
        let created = try await store.append(.create(action, id: ID<Mutation>(rawValue: UUID())))
        #expect(created.sequence != nil)

        let tail = try await store.mutations(
          since: PullCursor(lastSequence: created.sequence.map { $0 - 1 }))
        let readBack = try #require(tail.first { $0.id == created.id })
        #expect(readBack.sequence == created.sequence)
        #expect(readBack.entityID == action.id.rawValue)

        let materialized = try #require(try await store.materializedAction(id: action.id))
        #expect(materialized.title == action.title)
        #expect(materialized.priority == .medium)

        _ = try await store.append(.deleteAction(action.id, id: ID<Mutation>(rawValue: UUID())))
        #expect(try await store.materializedAction(id: action.id) == nil)
      }
    }
  }

  /// The real-Postgres analogue of the in-memory reject-path tests (JB-260): a
  /// push batch with one mutation referencing a tombstoned entity comes back
  /// with that mutation rejected and a reason, while a valid mutation
  /// elsewhere in the same batch still lands and the tombstoned row stays
  /// tombstoned (never resurrected, never corrupted).
  @Test(
    "Postgres: appendBatch rejects a write against a tombstoned entity, without corrupting state")
  func rejectsTombstonedReference() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random ids so this re-runs against a dirty DB.
        let doomed = Action(id: ID<Action>(rawValue: UUID()), title: "doomed \(UUID())")
        let known = Action(id: ID<Action>(rawValue: UUID()), title: "known \(UUID())")
        _ = try await store.append(.create(doomed, id: ID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(known, id: ID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.deleteAction(doomed.id, id: ID<Mutation>(rawValue: UUID())))

        let staleRename = Mutation.setActionFields(
          doomed.id, [.title("too late")], id: ID<Mutation>(rawValue: UUID()))
        let validRename = Mutation.setActionFields(
          known.id, [.title("renamed \(UUID())")], id: ID<Mutation>(rawValue: UUID()))

        let result = try await store.appendBatch([staleRename, validRename])
        #expect(result.accepted.map(\.id) == [validRename.id])
        #expect(
          result.rejected == [RejectedAppend(id: staleRename.id, reason: .tombstonedReference)])

        #expect(try await store.materializedAction(id: doomed.id) == nil)
        let renamed = try #require(try await store.materializedAction(id: known.id))
        guard case .setFields(let changes) = validRename.operation,
          case .title(let expected) = changes[0]
        else {
          Issue.record("expected a title setFields")
          return
        }
        #expect(renamed.title == expected)
      }
    }
  }

  /// The real-Postgres analogue of the in-memory convergence test: concurrent
  /// `appendBatch` calls race through the connection pool. The transaction-level
  /// advisory lock serializes their sequence assignment + materialization, so the
  /// projection converges to the highest-sequence title writer — deterministic
  /// given the server order. Uses fresh random ids so it re-runs against a dirty DB.
  @Test("Postgres: concurrent appendBatch pushes converge to the log's total order")
  func concurrentConvergence() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random ids on every mutation so this test never collides with a
        // prior run's log rows or a sibling test's ids.
        let actionID = ID<Action>(rawValue: UUID())
        let action = Action(id: actionID, title: "start", priority: .medium)
        let createdSeq = try #require(
          try await store.append(.create(action, id: ID<Mutation>(rawValue: UUID()))).sequence)

        // Build the racing batches up-front; only the appends race.
        let batches: [[Mutation]] = (0..<12).map { i in
          [
            Mutation.setActionFields(
              actionID, [.title("t-\(i)")], id: ID<Mutation>(rawValue: UUID()),
              timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
          ]
        }

        await withThrowingTaskGroup(of: Void.self) { group in
          for batch in batches { group.addTask { _ = try await store.appendBatch(batch) } }
          try? await group.waitForAll()
        }

        // The winner per the server's chosen total order: the highest-sequence
        // title write against this action, read straight from the ordered log.
        let tail = try await store.mutations(since: PullCursor(lastSequence: createdSeq - 1))
        let winner = try #require(
          tail.filter { $0.entityID == actionID.rawValue }.filter {
            if case .setFields = $0.operation { return true } else { return false }
          }.max { ($0.sequence ?? 0) < ($1.sequence ?? 0) })
        guard case .setFields(let changes) = winner.operation,
          case .title(let winningTitle) = changes[0]
        else {
          Issue.record("expected a title setFields winner")
          return
        }

        let materialized = try #require(try await store.materializedAction(id: actionID))
        #expect(materialized.title == winningTitle)

        _ = try await store.append(.deleteAction(actionID, id: ID<Mutation>(rawValue: UUID())))
      }
    }
  }

  /// JB-259: `mutations(since:)` bounds a single page at
  /// ``ServerDatabase/mutationPullPageSize`` against real Postgres, not just the
  /// in-memory store, and looping the cursor forward still recovers the full,
  /// correctly-ordered tail.
  @Test("Postgres: mutations(since:) bounds a page and a looped pull recovers the full tail")
  func pullPageIsBounded() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // A distinct action per mutation (fresh ids so this re-runs against a
        // dirty DB) means every mutation is independently visible in the log.
        let count = mutationPullPageSize + 20
        var pushed: [ID<Mutation>] = []
        pushed.reserveCapacity(count)
        for _ in 0..<count {
          let mutationID = ID<Mutation>(rawValue: UUID())
          _ = try await store.append(
            .create(
              Action(id: ID<Action>(rawValue: UUID()), title: "page-test", priority: .none),
              id: mutationID))
          pushed.append(mutationID)
        }

        var cursor = PullCursor(lastSequence: 0)
        var collected: [Mutation] = []
        var pages = 0
        while true {
          let page = try await store.mutations(since: cursor)
          #expect(page.count <= mutationPullPageSize)
          if page.isEmpty { break }
          collected.append(contentsOf: page)
          cursor = PullCursor(lastSequence: page.last?.sequence)
          pages += 1
          if page.count < mutationPullPageSize { break }
        }

        // Only assert on this test's own mutations — a dirty DB may carry rows
        // from earlier runs before the cursor this test started reading from.
        let ours = collected.filter { pushed.contains($0.id) }
        #expect(pages > 1)
        #expect(ours.map(\.id) == pushed)
        #expect(zip(ours, ours.dropFirst()).allSatisfy { ($0.sequence ?? 0) < ($1.sequence ?? 0) })
      }
    }
  }
}
