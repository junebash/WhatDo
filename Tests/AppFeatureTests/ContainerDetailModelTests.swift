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

/// ``ContainerDetailModel`` tests (DO-22): rename, the On Hold ⇄ Active
/// toggle for both Project and Area, reparent (including the §8.1/§8.10 cycle
/// reject), clear-parent, the DO-93 inline-create-and-file sub-session, and
/// ``ContainerDetailModel/reset(for:)``. Mirrors ``ActionFieldsModelTests``'s
/// traits and read-back idiom: seed prerequisite entities by writing straight
/// to the store, then read back the MATERIALIZED row to prove the write's
/// effect.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct ContainerDetailModelTests {
  // MARK: setTitle

  @Test(
    "setTitle on a Project writes exactly one setProjectFields([.projectTitle]) and the row updates"
  ) func setTitleOnProjectWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let project = try seedProject(title: "Q3 launch")
    let model = ContainerDetailModel()

    #expect(model.setTitle("Renamed", for: .project(project)) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.projectTitle("Renamed")])

    let row = try #require(
      try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    )
    #expect(row.title == "Renamed")
  }

  @Test("setTitle on an Area writes exactly one setAreaFields([.areaTitle]) and the row updates")
  func setTitleOnAreaWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let model = ContainerDetailModel()

    #expect(model.setTitle("Renamed", for: .area(area)) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.areaTitle("Renamed")])

    let row = try #require(
      try await database.read { try AreaRecord.find(area.id.rawValue).fetchOne($0) }
    )
    #expect(row.title == "Renamed")
  }

  @Test("setTitle on a blank/whitespace-only title is a no-op") func setTitleBlankIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let project = try seedProject(title: "Q3 launch")
    let model = ContainerDetailModel()

    #expect(model.setTitle("   ", for: .project(project)) == false)

    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(model.errorMessage == nil)
  }

  @Test("a setTitle write failure surfaces errorMessage, returns false")
  func setTitleWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let area = try seedArea(title: "Health")

    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = ContainerDetailModel()

      #expect(model.setTitle("Renamed", for: .area(area)) == false)
      #expect(model.errorMessage != nil)
    }
  }

  // MARK: On Hold ⇄ Active toggle

  @Test("setProjectStatus(.onHold) on an active project writes and the row materializes On Hold")
  func setProjectStatusToOnHoldWrites() async throws {
    @Dependency(\.defaultDatabase) var database
    let project = try seedProject(title: "Q3 launch", status: .active)
    let model = ContainerDetailModel()

    #expect(model.setProjectStatus(.onHold, for: project.id) == true)

    let row = try #require(
      try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .onHold)
  }

  @Test(
    "setAreaStatus(.onHold) on an active area writes and the row materializes On Hold — proving the Area equivalent is exactly as wired as the Project gesture"
  ) func setAreaStatusToOnHoldWrites() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health", status: .active)
    let model = ContainerDetailModel()

    #expect(model.setAreaStatus(.onHold, for: area.id) == true)

    let row = try #require(
      try await database.read { try AreaRecord.find(area.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .onHold)
  }

  @Test("setAreaStatus(.active) on an on-hold area reactivates it")
  func setAreaStatusToActiveReactivates() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health", status: .onHold)
    let model = ContainerDetailModel()

    #expect(model.setAreaStatus(.active, for: area.id) == true)

    let row = try #require(
      try await database.read { try AreaRecord.find(area.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .active)
  }

  // MARK: setParent / reparent

  @Test("setParent on a Project to an Area writes exactly one setProjectFields([.projectParent])")
  func setParentOnProjectToAreaWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let project = try seedProject(title: "Q3 launch")
    let model = ContainerDetailModel()

    #expect(model.setParent(.area(area.id), for: .project(project)) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.projectParent(.area(area.id))])

    let row = try #require(
      try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == .area(area.id))
  }

  @Test("setParent on an Area to another Area writes exactly one setAreaFields([.areaParent])")
  func setParentOnAreaToAreaWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let parentArea = try seedArea(title: "Health")
    let childArea = try seedArea(title: "Fitness")
    let model = ContainerDetailModel()

    #expect(model.setParent(.area(parentArea.id), for: .area(childArea)) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.areaParent(parentArea.id)])

    let row = try #require(
      try await database.read { try AreaRecord.find(childArea.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == parentArea.id.rawValue)
  }

  @Test(
    "reparenting a project under its own descendant is rejected locally as a cycle — parent stays unchanged, errorMessage is set"
  ) func reparentIntoOwnDescendantIsRejectedAsCycle() async throws {
    @Dependency(\.defaultDatabase) var database
    let parent = try seedProject(title: "Q3 launch")
    let child = try seedProject(title: "Sub-project", parent: .project(parent.id))
    let model = ContainerDetailModel()

    // parent -> child would close a loop: parent is already child's parent.
    #expect(model.setParent(.project(child.id), for: .project(parent)) == false)
    #expect(model.errorMessage != nil)

    let row = try #require(
      try await database.read { try ProjectRecord.find(parent.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == nil)
  }

  @Test("clearParent on a parented project writes projectParent(nil) and the row becomes top-level")
  func clearParentOnProjectWrites() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let project = try seedProject(title: "Q3 launch", parent: .area(area.id))
    let model = ContainerDetailModel()

    #expect(model.clearParent(for: .project(project)) == true)

    let row = try #require(
      try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == nil)
  }

  @Test("clearParent on a parented area writes areaParent(nil) and the row becomes top-level")
  func clearParentOnAreaWrites() async throws {
    @Dependency(\.defaultDatabase) var database
    let parentArea = try seedArea(title: "Health")
    let childArea = try seedArea(title: "Fitness", parent: parentArea.id)
    let model = ContainerDetailModel()

    #expect(model.clearParent(for: .area(childArea)) == true)

    let row = try #require(
      try await database.read { try AreaRecord.find(childArea.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == nil)
  }

  // MARK: reset(for:)

  @Test("reset(for: .project) clears transient state and seeds the picker with no kind filter")
  func resetForProjectSeedsUnfilteredPicker() throws {
    let area = try seedArea(title: "Health")
    let project = try seedProject(title: "Q3 launch", parent: .area(area.id))
    let model = ContainerDetailModel()
    model.beginCreateContainer(.project)
    model.picker.kindFilter = .area

    model.reset(for: .project(project))

    #expect(model.containerCreate == nil)
    #expect(model.errorMessage == nil)
    #expect(model.picker.kindFilter == nil)
    #expect(model.picker.selection == .area(area.id))
  }

  @Test("reset(for: .area) clears transient state and filters the picker to areas only")
  func resetForAreaFiltersPickerToAreas() throws {
    let parentArea = try seedArea(title: "Health")
    let childArea = try seedArea(title: "Fitness", parent: parentArea.id)
    let model = ContainerDetailModel()

    model.reset(for: .area(childArea))

    #expect(model.picker.kindFilter == .area)
    #expect(model.picker.selection == .area(parentArea.id))
  }

  @Test("reset(for: nil) clears the picker's selection and kind filter")
  func resetForNilClearsPicker() throws {
    let area = try seedArea(title: "Health")
    let model = ContainerDetailModel()
    model.picker.selection = .area(area.id)
    model.picker.kindFilter = .area

    model.reset(for: nil)

    #expect(model.picker.selection == nil)
    #expect(model.picker.kindFilter == nil)
  }

  // MARK: DO-93 inline container creation

  @Test(
    "commitCreateContainer(for:) on a Project target creates, selects the created node, and produces exactly two mutations: create then setProjectFields([.projectParent])"
  ) func commitCreateContainerFilesProject() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let project = try seedProject(title: "Q3 launch")
    let model = ContainerDetailModel()
    model.reset(for: .project(project))
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "Health"

    model.commitCreateContainer(for: .project(project))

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
    #expect(changes == [.projectParent(.area(area.id))])

    let row = try #require(
      try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == .area(area.id))
  }

  @Test("commitCreateContainer(for:) on a blank title is a no-op")
  func commitCreateContainerOnBlankTitleIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let area = try seedArea(title: "Health")
    let model = ContainerDetailModel()
    model.reset(for: .area(area))
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "   "

    model.commitCreateContainer(for: .area(area))

    #expect(model.containerCreate != nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }
}

// MARK: - Seed helpers (direct DB writes, bypassing SyncEngine so
// pendingMutations() reflects only what ContainerDetailModel itself produces)

@MainActor private func seedArea(
  title: String,
  status: AreaStatusCategory = .active,
  parent: SharedUtilities.EntityID<Area>? = nil
) throws -> Area {
  @Dependency(\.defaultDatabase) var database
  let area = Area(title: title, status: status, parent: parent)
  try database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }
  return area
}

@MainActor private func seedProject(
  title: String,
  status: ProjectStatusCategory = .active,
  parent: ProjectParent? = nil
) throws -> Project {
  @Dependency(\.defaultDatabase) var database
  let project = Project(title: title, status: status, parent: parent)
  try database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db) }
  return project
}
