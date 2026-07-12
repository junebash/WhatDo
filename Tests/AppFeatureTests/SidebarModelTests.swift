import DatabaseClient
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedUtilities
import Testing

@testable import AppFeature

/// Isolated tests for ``SidebarModel/containerTree``'s in-memory tree build:
/// nesting/depth, on-hold dimming, and that tombstoned rows never surface —
/// mirroring the ``ListFeatureTests``/``AppFeatureTests`` convention of
/// testing the `@Observable` model directly, not the SwiftUI view tree.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct SidebarModelTests
{
  @Test("a root area with no projects is a single depth-0 row") func rootAreaAloneIsDepthZero()
    async throws
  {
    let area = Area(title: "Health")
    try insert(area)

    let model = SidebarModel()
    try await model.load()

    #expect(
      model.containerTree == [
        ContainerTreeRow(
          id: "area-\(area.id.rawValue.uuidString)", title: "Health", kind: .area, depth: 0,
          isOnHold: false)
      ])
  }

  @Test("a project directly filed under an area nests one level beneath it")
  func projectUnderAreaNestsOneLevel() async throws {
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)

    let model = SidebarModel()
    try await model.load()

    #expect(model.containerTree.map(\.title) == ["Health", "Run a 5k"])
    #expect(model.containerTree.map(\.depth) == [0, 1])
    #expect(model.containerTree.map(\.kind) == [.area, .project])
  }

  @Test("a project nested under another project sits two levels beneath its area")
  func projectUnderProjectNestsTwoLevels() async throws {
    let area = Area(title: "Health")
    let parentProject = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    let subProject = Project(
      title: "Build a training plan", status: .active, parent: .project(parentProject.id))
    try insert(area)
    try insert(parentProject)
    try insert(subProject)

    let model = SidebarModel()
    try await model.load()

    #expect(model.containerTree.map(\.title) == ["Health", "Run a 5k", "Build a training plan"])
    #expect(model.containerTree.map(\.depth) == [0, 1, 2])
  }

  @Test("an on-hold project is dimmed; an active sibling is not") func onHoldProjectIsDimmed()
    async throws
  {
    let active = Project(title: "Active project", status: .active)
    let onHold = Project(title: "Paused project", status: .onHold)
    try insert(active)
    try insert(onHold)

    let model = SidebarModel()
    try await model.load()

    let activeRow = try #require(model.containerTree.first { $0.title == "Active project" })
    let onHoldRow = try #require(model.containerTree.first { $0.title == "Paused project" })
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

    let model = SidebarModel()
    try await model.load()

    #expect(model.containerTree.map(\.title) == ["Health"])
  }
}

/// Write one area straight into the client store, bypassing the sync engine —
/// this suite is testing ``SidebarModel``'s tree derivation, not mutation
/// plumbing already covered by ``ListFeatureTests``/``DatabaseClientTests``.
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
