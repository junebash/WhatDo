import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import ContainerPickerFeature
@testable import DatabaseClient

/// Isolated tests for ``ContainerPickerModel``'s in-memory tree build:
/// nesting/depth, on-hold dimming, and that tombstoned rows never surface —
/// mirroring ``AppFeatureTests/SidebarModelTests``'s structure (the identical
/// flatten, intentionally duplicated per DO-28 design doc §3) and its
/// `insert(_:tombstoned:)` direct-DB-write seeding idiom.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct ContainerPickerFeatureTests {
  @Test("an empty tree has no rows") func emptyTreeHasNoRows() async throws {
    let model = ContainerPickerModel()
    try await model.load()

    #expect(model.rows.isEmpty)
  }

  @Test("a root area with no projects is a single depth-0 row keyed by .area(area.id)")
  func rootAreaAloneIsDepthZero() async throws {
    let area = Area(title: "Health")
    try insert(area)

    let model = ContainerPickerModel()
    try await model.load()

    #expect(
      model.rows == [
        ContainerPickerRow(node: .area(area.id), title: "Health", depth: 0, isOnHold: false)
      ]
    )
  }

  @Test("a project directly filed under an area nests one level beneath it")
  func projectUnderAreaNestsOneLevel() async throws {
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)

    let model = ContainerPickerModel()
    try await model.load()

    #expect(model.rows.map(\.title) == ["Health", "Run a 5k"])
    #expect(model.rows.map(\.depth) == [0, 1])
    #expect(model.rows.map(\.node) == [.area(area.id), .project(project.id)])
  }

  @Test("a project nested under another project sits two levels beneath its area")
  func projectUnderProjectNestsTwoLevels() async throws {
    let area = Area(title: "Health")
    let parentProject = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    let subProject = Project(
      title: "Build a training plan",
      status: .active,
      parent: .project(parentProject.id)
    )
    try insert(area)
    try insert(parentProject)
    try insert(subProject)

    let model = ContainerPickerModel()
    try await model.load()

    #expect(model.rows.map(\.title) == ["Health", "Run a 5k", "Build a training plan"])
    #expect(model.rows.map(\.depth) == [0, 1, 2])
  }

  @Test("an on-hold project's row is isOnHold; an active sibling is not")
  func onHoldProjectIsFlagged() async throws {
    let active = Project(title: "Active project", status: .active)
    let onHold = Project(title: "Paused project", status: .onHold)
    try insert(active)
    try insert(onHold)

    let model = ContainerPickerModel()
    try await model.load()

    let activeRow = try #require(model.rows.first { $0.title == "Active project" })
    let onHoldRow = try #require(model.rows.first { $0.title == "Paused project" })
    #expect(activeRow.isOnHold == false)
    #expect(onHoldRow.isOnHold == true)
  }

  @Test("tombstoned areas and projects never appear in the tree")
  func tombstonedContainersAreExcluded() async throws {
    let liveArea = Area(title: "Health")
    let tombstonedArea = Area(title: "Deleted area")
    let tombstonedProject = Project(title: "Deleted project")
    try insert(liveArea)
    try insert(tombstonedArea, tombstoned: true)
    try insert(tombstonedProject, tombstoned: true)

    let model = ContainerPickerModel()
    try await model.load()

    #expect(model.rows.map(\.title) == ["Health"])
  }

  @Test("top-level areas are listed before top-level projects")
  func topLevelAreasBeforeTopLevelProjects() async throws {
    let project = Project(title: "Q3 launch", status: .active)
    let area = Area(title: "Health")
    // Insert the project first so a naive "insertion order" implementation
    // would fail this — the row order must come from areas-then-projects, not
    // from createdAt.
    try insert(project)
    try insert(area)

    let model = ContainerPickerModel()
    try await model.load()

    #expect(model.rows.map(\.title) == ["Health", "Q3 launch"])
  }

  // MARK: - kindFilter (DO-22 Area reparent)

  @Test("kindFilter(.area) omits every project row, including ones nested under a live area")
  func areaKindFilterOmitsProjects() async throws {
    let area = Area(title: "Health")
    let topLevelProject = Project(title: "Q3 launch", status: .active)
    let nestedProject = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(topLevelProject)
    try insert(nestedProject)

    let model = ContainerPickerModel(kindFilter: .area)
    try await model.load()

    #expect(model.rows.map(\.title) == ["Health"])
    #expect(model.rows.allSatisfy { $0.kind == .area })
  }

  @Test("with no kindFilter, projects appear alongside areas as usual")
  func noKindFilterIncludesProjects() async throws {
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)

    let model = ContainerPickerModel()
    try await model.load()

    #expect(model.rows.map(\.title) == ["Health", "Run a 5k"])
  }

}

/// Write one area straight into the client store, bypassing the sync engine —
/// this suite is testing ``ContainerPickerModel``'s tree derivation, not
/// mutation plumbing already covered elsewhere.
@MainActor private func insert(_ area: Area, tombstoned: Bool = false) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try AreaRecord.upsert { AreaRecord(area, tombstoned: tombstoned) }.execute(db)
  }
}

/// Write one project straight into the client store, bypassing the sync engine.
@MainActor private func insert(_ project: Project, tombstoned: Bool = false) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try ProjectRecord.upsert { ProjectRecord(project, tombstoned: tombstoned) }.execute(db)
  }
}
