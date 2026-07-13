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

/// ``ActionFieldsModel`` tests (DO-94): each field write is immediate and
/// independent (no Clarify-style batching), the DO-93 inline-create-and-file
/// sub-session, and ``ActionFieldsModel/reset(currentParent:)``. Mirrors
/// ``ClarifyModelTests``'s traits and read-back idiom: seed prerequisite
/// entities by writing straight to the store (so `pendingMutations()` reflects
/// only what ``ActionFieldsModel`` itself produced), then read back the
/// MATERIALIZED row to prove the write's effect.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct ActionFieldsModelTests
{
  // MARK: setTitle

  @Test("setTitle writes exactly one setActionFields([.title]) and the row updates")
  func setTitleWritesOneFieldChange() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setTitle("Renamed", for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.title("Renamed")])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.title == "Renamed")
  }

  @Test("setTitle on a blank/whitespace-only title is a no-op") func setTitleBlankIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setTitle("   ", for: action.id) == false)

    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(model.errorMessage == nil)
  }

  @Test("a setTitle write failure surfaces errorMessage, returns false")
  func setTitleWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let action = try seedTriageAction(title: "Needs filing")

    try withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = ActionFieldsModel()

      #expect(model.setTitle("Renamed", for: action.id) == false)
      #expect(model.errorMessage != nil)
    }
  }

  // MARK: setStatus

  @Test("setStatus on an already-parented action writes and the row updates")
  func setStatusOnParentedActionWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing", parent: .area(area.id))
    let model = ActionFieldsModel()

    #expect(model.setStatus(.backlog, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.status(.backlog)])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.status == .backlog)
  }

  @Test(
    "setStatus on a still-parentless Triage action is rejected by the store — status stays Triage, errorMessage is set"
  ) func setStatusOnParentlessTriageActionIsRejected() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    // The write is attempted (no client-side pre-guard — "features just
    // surface rejections"), and the store's §8.1 parent-required rule rejects
    // it locally and synchronously (MutationValidation.containmentReason).
    #expect(model.setStatus(.backlog, for: action.id) == false)
    #expect(model.errorMessage != nil)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.status == .triage)
  }

  // MARK: setParent

  @Test("setParent to an Area writes exactly one setActionFields([.parent]) and the row updates")
  func setParentToAreaWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setParent(.area(area.id), for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.parent(.area(area.id))])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.parent == .area(area.id))
  }

  @Test("setParent to a Project writes exactly one setActionFields([.parent]) and the row updates")
  func setParentToProjectWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let project = try seedProject(title: "Q3 launch")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setParent(.project(project.id), for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.parent(.project(project.id))])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.parent == .project(project.id))
  }

  @Test("a setParent write failure surfaces errorMessage, returns false")
  func setParentWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")

    try withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = ActionFieldsModel()

      #expect(model.setParent(.area(area.id), for: action.id) == false)
      #expect(model.errorMessage != nil)
    }
  }

  // MARK: Independent ordering (the batching-is-unnecessary proof)

  @Test(
    "setParent then setStatus on a Triage action lands two independent mutations: (status: .backlog, parent: area)"
  ) func setParentThenSetStatusLandsTwoIndependentMutations() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setParent(.area(area.id), for: action.id) == true)
    #expect(model.setStatus(.backlog, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 2)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.status == .backlog)
    #expect(row.parent == .area(area.id))
  }

  // MARK: DO-93 inline container creation

  @Test("beginCreateContainer/cancelCreateContainer toggle containerCreate without writing")
  func beginAndCancelCreateContainerToggle() throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = ActionFieldsModel()

    model.beginCreateContainer(.area)
    #expect(model.containerCreate != nil)
    #expect(model.containerCreate?.kind == .area)

    model.cancelCreateContainer()
    #expect(model.containerCreate == nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("beginCreateContainer is reentrancy-safe — a second call preserves the in-progress title")
  func beginCreateContainerIsReentrancySafe() throws {
    let model = ActionFieldsModel()

    model.beginCreateContainer(.project)
    model.containerCreate?.title = "Half-typed"
    model.beginCreateContainer(.project)

    #expect(model.containerCreate?.title == "Half-typed")
  }

  @Test(
    "commitCreateContainer(for:), called alone, clears containerCreate, selects the created node, and produces exactly two mutations: create then setActionFields([.parent])"
  ) func commitCreateContainerCreatesSelectsAndFiles() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "Health"

    model.commitCreateContainer(for: action.id)

    #expect(model.containerCreate == nil)
    #expect(model.picker.selection != nil)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 2)
    guard case .createArea(let area) = mutations[0].operation else {
      Issue.record("expected the first mutation to be createArea")
      return
    }
    guard case .setFields(let changes) = mutations[1].operation else {
      Issue.record("expected the second mutation to be setFields")
      return
    }
    #expect(changes == [.parent(.area(area.id))])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.parent == .area(area.id))
  }

  @Test("commitCreateContainer(for:) on a blank title is a no-op")
  func commitCreateContainerOnBlankTitleIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "   "

    model.commitCreateContainer(for: action.id)

    #expect(model.containerCreate != nil)
    #expect(model.picker.selection == nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  // MARK: reset

  @Test(
    "reset(currentParent:) clears containerCreate and errorMessage, and re-seeds picker.selection")
  func resetClearsTransientStateAndReseedsPicker() throws {
    struct SomeError: Error {}
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    model.beginCreateContainer(.project)
    try withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      _ = model.setTitle("x", for: action.id)
    }
    #expect(model.containerCreate != nil)
    #expect(model.errorMessage != nil)

    model.reset(currentParent: .area(area.id))

    #expect(model.containerCreate == nil)
    #expect(model.errorMessage == nil)
    #expect(model.picker.selection == .area(area.id))
  }

  @Test("reset(currentParent: nil) re-seeds picker.selection to nil")
  func resetWithNilParentClearsPickerSelection() throws {
    let area = try seedArea(title: "Health")
    let model = ActionFieldsModel()
    model.picker.selection = .area(area.id)

    model.reset(currentParent: nil)

    #expect(model.picker.selection == nil)
  }
}

// MARK: - Seed helpers (direct DB writes, bypassing SyncEngine so
// pendingMutations() reflects only what ActionFieldsModel itself produces)

@MainActor private func seedTriageAction(title: String, parent: ActionParent? = nil) throws
  -> Action
{
  @Dependency(\.defaultDatabase) var database
  let action = Action(title: title, status: .triage, parent: parent)
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
  return action
}

@MainActor private func seedArea(title: String) throws -> Area {
  @Dependency(\.defaultDatabase) var database
  let area = Area(title: title)
  try database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }
  return area
}

@MainActor private func seedProject(title: String) throws -> Project {
  @Dependency(\.defaultDatabase) var database
  let project = Project(title: title)
  try database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db) }
  return project
}
