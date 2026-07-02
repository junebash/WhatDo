import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import DatabaseClient

@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct DatabaseClientTests
{
  @Dependency(\.databaseClient) var databaseClient
  @Dependency(\.defaultDatabase) var database

  // MARK: Done-when acceptance

  @Test("The list UI can observe actions reactively") func observesActionsReactively() async throws
  {
    @FetchAll(ActionRecord.live) var records: [ActionRecord]

    #expect(records.isEmpty)

    let action = Action(title: "Water the plants")
    try databaseClient.enqueue(.create(action))
    try await $records.load()

    #expect(records.map(\.action) == [action])
  }

  @Test("A local mutation lands in both the materialized table and the outbox")
  func localMutationLandsInBothTables() async throws {
    let action = Action(title: "Buy milk")
    try databaseClient.enqueue(.create(action))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])

    let pending = try databaseClient.pendingMutations()
    #expect(pending.count == 1)
    #expect(pending.first?.entityID == action.id.rawValue)
    #expect(pending.first?.operation == .createAction(action))
  }

  // MARK: Materialization semantics

  @Test("setFields overwrites a materialized action field and still queues the mutation")
  func setFieldsUpdatesMaterializedField() async throws {
    let action = Action(title: "Draft")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.setActionFields(action.id, [.title("Final"), .priority(.high)]))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.count == 1)
    #expect(materialized.first?.title == "Final")
    #expect(materialized.first?.priority == .high)
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("delete tombstones the action so it drops out of the live projection")
  func deleteTombstonesAction() async throws {
    let action = Action(title: "Temporary")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.deleteAction(action.id))

    let live = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(live.isEmpty)

    // The row is retained (tombstoned) so a re-create is ignored — a tombstone is
    // terminal, mirroring WorldState.
    try databaseClient.enqueue(.create(action))
    let stillGone = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(stillGone.isEmpty)
  }

  @Test("setCoefficient materializes into the coefficients table") func setCoefficientMaterializes()
    async throws
  {
    try databaseClient.enqueue(.setCoefficient(.high, to: 2.5))
    try databaseClient.enqueue(.setCoefficient(.high, to: 3.0))
    try databaseClient.enqueue(.setCoefficient(.low, to: 0.5))

    let coefficients = try await database.read {
      try CoefficientRecord.order(by: \.priority).fetchAll($0)
    }
    #expect(
      coefficients == [
        CoefficientRecord(priority: .high, value: 3.0),
        CoefficientRecord(priority: .low, value: 0.5),
      ])
  }

  // MARK: Containment (§8.1/§8.4, JB-276)

  @Test("enqueue refuses a parentless non-Triage create and applies nothing")
  func enqueueRejectsOrphanCreate() async throws {
    let orphan = Action(title: "Floating", status: .toDo)
    #expect(throws: DatabaseClientError.rejected(.missingParent)) {
      try databaseClient.enqueue(.create(orphan))
    }

    // Neither the materialized table nor the outbox was touched.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.isEmpty)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("enqueue refuses promoting a parentless Triage action out of Triage")
  func enqueueRejectsOrphanPromotion() async throws {
    // A bare capture (Triage, parentless) is accepted.
    let action = Action(title: "Captured")
    try databaseClient.enqueue(.create(action))

    // Moving it to To Do without also giving it a parent breaks containment.
    #expect(throws: DatabaseClientError.rejected(.missingParent)) {
      try databaseClient.enqueue(.setActionFields(action.id, [.status(.toDo)]))
    }
    // The optimistic To Do write was refused; the action stays as captured.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])
    #expect(try databaseClient.pendingMutations().count == 1)

    // The same promotion carrying a parent is accepted.
    try databaseClient.enqueue(
      .setActionFields(action.id, [.status(.toDo), .parent(.area(ID<Area>(rawValue: UUID())))]))
    let promoted = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(promoted.first?.status == .toDo)
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  // MARK: Containment cycles (§8.1/§8.10, JB-277)

  @Test("enqueue refuses a project set as its own parent") func enqueueRejectsSelfParent()
    async throws
  {
    let project = Project(title: "Loopy")
    try databaseClient.enqueue(.create(project))

    #expect(throws: DatabaseClientError.rejected(.cycle)) {
      try databaseClient.enqueue(
        .setProjectFields(project.id, [.projectParent(.project(project.id))]))
    }
    // The optimistic self-parent write was refused; the project stays
    // top-level.
    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first?.parent == nil)
    #expect(try databaseClient.pendingMutations().count == 1)
  }

  @Test("enqueue refuses a deep reparent that would close a containment loop")
  func enqueueRejectsDeepCycle() async throws {
    // A -> B -> C: B's parent is A, C's parent is B.
    let projectA = Project(title: "A")
    let projectB = Project(title: "B", parent: .project(projectA.id))
    let projectC = Project(title: "C", parent: .project(projectB.id))
    try databaseClient.enqueue(.create(projectA))
    try databaseClient.enqueue(.create(projectB))
    try databaseClient.enqueue(.create(projectC))

    // Reparenting A under C would close the loop A -> B -> C -> A.
    #expect(throws: DatabaseClientError.rejected(.cycle)) {
      try databaseClient.enqueue(
        .setProjectFields(projectA.id, [.projectParent(.project(projectC.id))]))
    }
    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first { $0.id == projectA.id.rawValue }?.parent == nil)

    // A legal reparent elsewhere in the same graph — moving A under an
    // unrelated, freshly-created area — is accepted.
    let area = Area(title: "Somewhere else")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(.setProjectFields(projectA.id, [.projectParent(.area(area.id))]))
    let reparented = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(reparented.first { $0.id == projectA.id.rawValue }?.parent == .area(area.id))
  }

  // MARK: Project materialization

  @Test("The UI can observe projects reactively") func observesProjectsReactively() async throws {
    @FetchAll(ProjectRecord.live) var records: [ProjectRecord]

    #expect(records.isEmpty)

    let project = Project(title: "Plant a garden")
    try databaseClient.enqueue(.create(project))
    try await $records.load()

    #expect(records.map(\.project) == [project])
  }

  @Test("setFields overwrites a materialized project field and still queues the mutation")
  func setFieldsUpdatesMaterializedProjectField() async throws {
    let area = Area(title: "Home")
    let project = Project(title: "Draft plan")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(
      .setProjectFields(
        project.id,
        [.projectTitle("Final plan"), .projectStatus(.active), .projectParent(.area(area.id))]))

    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.count == 1)
    #expect(materialized.first?.title == "Final plan")
    #expect(materialized.first?.status == .active)
    #expect(materialized.first?.parent == .area(area.id))
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("delete tombstones the project so it drops out of the live projection")
  func deleteTombstonesProject() async throws {
    let project = Project(title: "Temporary project")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(.deleteProject(project.id))

    let live = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(live.isEmpty)

    // The row is retained (tombstoned) so a re-create is ignored — a tombstone is
    // terminal, mirroring WorldState.
    try databaseClient.enqueue(.create(project))
    let stillGone = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(stillGone.isEmpty)
  }

  // MARK: Area materialization

  @Test("The UI can observe areas reactively") func observesAreasReactively() async throws {
    @FetchAll(AreaRecord.live) var records: [AreaRecord]

    #expect(records.isEmpty)

    let area = Area(title: "Health")
    try databaseClient.enqueue(.create(area))
    try await $records.load()

    #expect(records.map(\.area) == [area])
  }

  @Test("setFields overwrites a materialized area field and still queues the mutation")
  func setFieldsUpdatesMaterializedAreaField() async throws {
    let parent = Area(title: "Life")
    let area = Area(title: "Fitness")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(
      .setAreaFields(
        area.id, [.areaTitle("Wellness"), .areaStatus(.onHold), .areaParent(parent.id)]))

    let materialized = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(materialized.count == 1)
    #expect(materialized.first?.title == "Wellness")
    #expect(materialized.first?.status == .onHold)
    #expect(materialized.first?.parent == parent.id.rawValue)
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("delete tombstones the area so it drops out of the live projection")
  func deleteTombstonesArea() async throws {
    let area = Area(title: "Temporary area")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(.deleteArea(area.id))

    let live = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(live.isEmpty)

    // The row is retained (tombstoned) so a re-create is ignored — a tombstone is
    // terminal, mirroring WorldState.
    try databaseClient.enqueue(.create(area))
    let stillGone = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(stillGone.isEmpty)
  }

  // MARK: Persistence across re-open

  @Test("local optimistic project & area writes survive a re-open of the on-disk store")
  func localProjectAndAreaWritesSurviveReopen() async throws {
    // The suite's bootstrapped database is in-memory, so this test opens its own
    // on-disk store at an explicit, reopenable path — the same relaunch pattern
    // the vertical-slice integration test uses.
    let path = "\(NSTemporaryDirectory())whatdo-dbclient-reopen-\(UUID().uuidString).db"
    let project = Project(title: "Persisted project")
    let area = Area(title: "Persisted area")

    try await withDependencies {
      let database = try DatabasePool(path: path)
      try WhatDoDatabase.migrator().migrate(database)
      $0.defaultDatabase = database
    } operation: {
      @Dependency(\.databaseClient) var client
      try client.enqueue(.create(project))
      try client.enqueue(.create(area))
    }

    // "Relaunch": reopen the same file with a fresh connection and re-run the
    // (idempotent) migrator, exactly as the app entry point would.
    try await withDependencies {
      let database = try DatabasePool(path: path)
      try WhatDoDatabase.migrator().migrate(database)
      $0.defaultDatabase = database
    } operation: {
      @Dependency(\.defaultDatabase) var reopened
      @Dependency(\.databaseClient) var client
      let projects = try await reopened.read { try ProjectRecord.live.fetchAll($0) }
      let areas = try await reopened.read { try AreaRecord.live.fetchAll($0) }
      #expect(projects.map(\.project) == [project])
      #expect(areas.map(\.area) == [area])
      // The outbox survives too: the optimistic writes are still queued for push.
      #expect(try client.pendingMutations().count == 2)
    }
  }

  // MARK: Cursor & server acknowledgement

  @Test("the pull cursor defaults to initial and round-trips") func pullCursorRoundTrips() throws {
    #expect(try databaseClient.pullCursor() == .initial)

    try databaseClient.setPullCursor(PullCursor(lastSequence: 42))
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 42))
  }

  @Test("applying server mutations advances the cursor and clears the acked outbox entry")
  func applyServerMutationsAdvancesCursorAndClearsOutbox() async throws {
    let action = Action(title: "Sync me")
    let local = Mutation.create(action)
    try databaseClient.enqueue(local)
    #expect(try databaseClient.pendingMutations().count == 1)

    var ordered = local
    ordered.sequence = 7
    try databaseClient.applyServerMutations([ordered])

    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 7))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])
  }

  @Test("acknowledge removes the named mutations from the outbox")
  func acknowledgeRemovesFromOutbox() throws {
    let first = Mutation.create(Action(title: "One"))
    let second = Mutation.create(Action(title: "Two"))
    try databaseClient.enqueue(first)
    try databaseClient.enqueue(second)
    #expect(try databaseClient.pendingMutations().count == 2)

    try databaseClient.acknowledge([first.id])
    let pending = try databaseClient.pendingMutations()
    #expect(pending.map(\.id) == [second.id])
  }
}
