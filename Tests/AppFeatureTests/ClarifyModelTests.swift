import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing

@testable import AppFeature
@testable import ContainerPickerFeature
@testable import DatabaseClient

/// ``ClarifyModel`` tests (DO-28): the clarify session's commit choreography
/// (plain assign-parent vs. convert-to-project, §1/§6.1 of the design doc) and
/// its DO-93 inline-container-creation integration. Mirrors
/// ``ContainerCreateModelTests``'s traits and read-back idiom: seed prerequisite
/// entities by writing straight to the store (so `pendingMutations()` reflects
/// only what `ClarifyModel` itself produced), then read back the MATERIALIZED
/// row to prove the write's effect.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct ClarifyModelTests
{
  // MARK: canCommit

  @Test("canCommit is false with no selection and no convert; commit() writes nothing")
  func canCommitFalseWithNoSelectionNoConvert() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)

    #expect(model.canCommit == false)
    #expect(model.commit() == false)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("canCommit becomes true once a container is selected") func canCommitTrueOnceSelected()
    throws
  {
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)
    let area = try seedArea(title: "Health")

    model.picker.selection = .area(area.id)

    #expect(model.canCommit == true)
  }

  @Test("canCommit is true when converting, even with no selection")
  func canCommitTrueWhenConvertingWithNoSelection() throws {
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)

    model.convertToProject = true

    #expect(model.canCommit == true)
  }

  // MARK: Plain assign-parent

  @Test(
    "plain assign writes ONE setActionFields batch carrying [.parent, .status(.backlog)] — Area case"
  ) func plainAssignToAreaWritesOneBatch() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let area = try seedArea(title: "Health")
    let model = ClarifyModel(action: action)
    model.picker.selection = .area(area.id)

    #expect(model.commit() == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(Set(changes) == Set<FieldChange>([.parent(.area(area.id)), .status(.backlog)]))

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.status == .backlog)
    #expect(row.parent == .area(area.id))
  }

  @Test(
    "plain assign writes ONE setActionFields batch carrying [.parent, .status(.backlog)] — Project case"
  ) func plainAssignToProjectWritesOneBatch() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let project = try seedProject(title: "Q3 launch")
    let model = ClarifyModel(action: action)
    model.picker.selection = .project(project.id)

    #expect(model.commit() == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(Set(changes) == Set<FieldChange>([.parent(.project(project.id)), .status(.backlog)]))

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.status == .backlog)
    #expect(row.parent == .project(project.id))
  }

  @Test("a write failure on plain commit() surfaces errorMessage, returns false, leaves selection")
  func plainCommitWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let action = try seedTriageAction(title: "Needs filing")
    let area = try seedArea(title: "Health")

    try withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = ClarifyModel(action: action)
      model.picker.selection = .area(area.id)

      #expect(model.commit() == false)
      #expect(model.errorMessage != nil)
      #expect(model.picker.selection == .area(area.id))
    }
  }

  // MARK: Convert-to-project

  @Test("convert-only (no selection) writes exactly one .convertToProject")
  func convertOnlyWritesOneConvertMutation() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)
    model.convertToProject = true

    #expect(model.commit() == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .convertToProject = mutations[0].operation else {
      Issue.record("expected a convertToProject mutation")
      return
    }

    let actionRow = try await database.read {
      try ActionRecord.find(action.id.rawValue).fetchOne($0)
    }
    #expect(actionRow == nil)
    let projectRow = try #require(
      try await database.read { try ProjectRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(projectRow.parent == nil)
    #expect(projectRow.status == .onHold)
  }

  @Test(
    "convert + picked parent writes exactly two mutations in order: setActionFields([.parent]) then convertToProject"
  ) func convertWithParentWritesTwoMutationsInOrder() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let area = try seedArea(title: "Health")
    let model = ClarifyModel(action: action)
    model.picker.selection = .area(area.id)
    model.convertToProject = true

    #expect(model.commit() == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 2)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected the first mutation to be setFields")
      return
    }
    #expect(changes == [.parent(.area(area.id))])
    guard case .convertToProject = mutations[1].operation else {
      Issue.record("expected the second mutation to be convertToProject")
      return
    }

    let projectRow = try #require(
      try await database.read { try ProjectRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(projectRow.parent == .area(area.id))
  }

  // --- The load-bearing §6.1 test: parent-first ordering makes a failed
  // convert retry-safe, because the intermediate "Triage action with a parent"
  // state is one the rest of the app already tolerates.
  @Test("a failure on the SECOND write (the convert) leaves the parent set and is retry-safe")
  func convertFailureIsRetrySafe() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.syncEngine) var liveSyncEngine
    let realWrite = liveSyncEngine.write

    let action = try seedTriageAction(title: "Needs filing")
    let area = try seedArea(title: "Health")

    let callCount = LockIsolated(0)
    try await withDependencies {
      $0.syncEngine.write = { mutation in
        let n = callCount.withValue {
          $0 += 1
          return $0
        }
        if n == 2 { throw NSError(domain: "test", code: 1) }
        try realWrite(mutation)
      }
    } operation: {
      let model = ClarifyModel(action: action)
      model.picker.selection = .area(area.id)
      model.convertToProject = true

      // First attempt: write 1 (parent) succeeds, write 2 (convert) fails.
      #expect(model.commit() == false)
      #expect(model.errorMessage != nil)
      #expect(model.picker.selection == .area(area.id))

      // The entity is still a live Triage action carrying the parent — a
      // legal intermediate state (§8.4).
      let intermediate = try #require(
        try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
      #expect(intermediate.status == .triage)
      #expect(intermediate.parent == .area(area.id))

      // Retry: re-runs commit() unchanged. Write 3 (parent, idempotent) and
      // write 4 (convert) both pass through to the real write this time.
      #expect(model.commit() == true)
    }

    let projectRow = try #require(
      try await database.read { try ProjectRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(projectRow.parent == .area(area.id))
    // 3 mutations reached the store: write 1 (parent) and the two retry
    // writes (parent again, then convert) — the failed write 2 never touches
    // the outbox, since the stub throws before delegating to the real write.
    #expect(try databaseClient.pendingMutations().count == 3)
  }

  // MARK: DO-93 inline container creation

  @Test("beginCreateContainer/cancelCreateContainer toggle containerCreate without writing")
  func beginAndCancelCreateContainerToggle() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)

    model.beginCreateContainer(.area)
    #expect(model.containerCreate != nil)
    #expect(model.containerCreate?.kind == .area)

    model.cancelCreateContainer()
    #expect(model.containerCreate == nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("beginCreateContainer is reentrancy-safe — a second call preserves the in-progress title")
  func beginCreateContainerIsReentrancySafe() throws {
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)

    model.beginCreateContainer(.project)
    model.containerCreate?.title = "Half-typed"
    model.beginCreateContainer(.project)

    #expect(model.containerCreate?.title == "Half-typed")
  }

  @Test(
    "commitCreateContainer() on success clears containerCreate, selects the created node, and does not file the action"
  ) func commitCreateContainerSelectsWithoutFiling() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "Health"

    model.commitCreateContainer()

    #expect(model.containerCreate == nil)
    #expect(model.picker.selection != nil)
    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .createArea = mutations[0].operation else {
      Issue.record("expected only a createArea mutation — no setActionFields yet")
      return
    }
  }

  @Test("commitCreateContainer() on a blank title is a no-op")
  func commitCreateContainerOnBlankTitleIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "   "

    model.commitCreateContainer()

    #expect(model.containerCreate != nil)
    #expect(model.picker.selection == nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  // --- The load-bearing "P6 exit criterion at model level" integration test.
  @Test("empty tree → create an Area inline → commit files the action into it, out of Triage")
  func emptyTreeCreateAreaInlineThenClarify() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)
    try await model.load()
    #expect(model.picker.rows.isEmpty)

    model.beginCreateContainer(.area)
    model.containerCreate?.title = "Health"
    model.commitCreateContainer()
    try await model.picker.load()

    #expect(model.commit() == true)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.status == .backlog)
    guard case .area(let areaID) = model.picker.selection else {
      Issue.record("expected the picker to have selected the newly-created area")
      return
    }
    #expect(row.parent == .area(areaID))
  }

  // MARK: selectedParentIsOnHold (DO-105)

  // --- The two cases DO-105 names explicitly: an existing On Hold project
  // picked from the tree, and a clarify-created project (defaults On Hold
  // per Project.init, mirroring convertToProject's own "starts On Hold").
  // Each expect-false counterpart also asserts the row is actually loaded
  // (not just absent from an empty tree), so a forgotten `load()` can't make
  // the assertion pass for the wrong reason.

  @Test("selectedParentIsOnHold is false before any selection")
  func selectedParentIsOnHoldFalseWithNoSelection() throws {
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)

    #expect(model.selectedParentIsOnHold == false)
  }

  @Test("selectedParentIsOnHold is true when the picked EXISTING project is On Hold")
  func selectedParentIsOnHoldTrueForExistingOnHoldProject() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    // Project.init defaults to .onHold (PRD §8.4) — no explicit status needed.
    let project = try seedProject(title: "Q3 launch")
    let model = ClarifyModel(action: action)
    try await model.load()
    model.picker.selection = .project(project.id)

    #expect(model.selectedParentIsOnHold == true)
  }

  @Test("selectedParentIsOnHold is false when the picked EXISTING project is Active")
  func selectedParentIsOnHoldFalseForExistingActiveProject() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    let project = try seedProject(title: "Q3 launch", status: .active)
    let model = ClarifyModel(action: action)
    try await model.load()
    model.picker.selection = .project(project.id)

    // Guards against a vacuously-passing false (e.g. an unloaded/empty tree).
    #expect(model.picker.rows.contains { $0.node == .project(project.id) })
    #expect(model.selectedParentIsOnHold == false)
  }

  @Test("selectedParentIsOnHold is true when the picked EXISTING area is On Hold")
  func selectedParentIsOnHoldTrueForExistingOnHoldArea() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    let area = try seedArea(title: "Someday", status: .onHold)
    let model = ClarifyModel(action: action)
    try await model.load()
    model.picker.selection = .area(area.id)

    #expect(model.selectedParentIsOnHold == true)
  }

  @Test("selectedParentIsOnHold is false when the picked EXISTING area is Active")
  func selectedParentIsOnHoldFalseForExistingActiveArea() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    // Area.init defaults to .active (PRD §8.4).
    let area = try seedArea(title: "Health")
    let model = ClarifyModel(action: action)
    try await model.load()
    model.picker.selection = .area(area.id)

    #expect(model.picker.rows.contains { $0.node == .area(area.id) })
    #expect(model.selectedParentIsOnHold == false)
  }

  @Test(
    "selectedParentIsOnHold is true after inline-creating a Project — DO-93's create defaults On Hold, same as convertToProject"
  ) func selectedParentIsOnHoldTrueAfterCreatingProjectInline() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)
    model.beginCreateContainer(.project)
    model.containerCreate?.title = "New initiative"
    model.commitCreateContainer()
    try await model.picker.load()

    #expect(model.selectedParentIsOnHold == true)
  }

  @Test("selectedParentIsOnHold is false after inline-creating an Area — Area.init defaults Active")
  func selectedParentIsOnHoldFalseAfterCreatingAreaInline() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    let model = ClarifyModel(action: action)
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "Health"
    model.commitCreateContainer()
    try await model.picker.load()

    #expect(model.picker.rows.contains { $0.node == model.picker.selection })
    #expect(model.selectedParentIsOnHold == false)
  }

  // --- Non-blocking: the caption informs, it never gates the commit itself
  // (DO-105's explicit "Done when" criterion). Mirrors convertToProject,
  // which starts On Hold unconditionally and has never blocked commit.
  @Test("an On Hold parent does not block commit — canCommit and commit() both succeed")
  func onHoldParentDoesNotBlockCommit() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    let project = try seedProject(title: "Q3 launch")
    let model = ClarifyModel(action: action)
    try await model.load()
    model.picker.selection = .project(project.id)

    #expect(model.selectedParentIsOnHold == true)
    #expect(model.canCommit == true)
    #expect(model.commit() == true)
  }
}

// MARK: - Seed helpers (direct DB writes, bypassing SyncEngine so
// pendingMutations() reflects only what ClarifyModel itself produces)

@MainActor private func seedTriageAction(title: String) throws -> Action {
  @Dependency(\.defaultDatabase) var database
  let action = Action(title: title, status: .triage)
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
  return action
}

@MainActor private func seedArea(title: String, status: AreaStatusCategory = .active) throws -> Area
{
  @Dependency(\.defaultDatabase) var database
  let area = Area(title: title, status: status)
  try database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }
  return area
}

@MainActor private func seedProject(title: String, status: ProjectStatusCategory = .onHold) throws
  -> Project
{
  @Dependency(\.defaultDatabase) var database
  let project = Project(title: title, status: status)
  try database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db) }
  return project
}
