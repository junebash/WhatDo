import DatabaseClient
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine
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
  .dependencies { try $0.bootstrapDatabase() }
) struct SidebarModelTests {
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
          id: "area-\(area.id.rawValue.uuidString)",
          title: "Health",
          kind: .area,
          depth: 0,
          isOnHold: false,
          node: .area(area.id)
        )
      ]
    )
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
      title: "Build a training plan",
      status: .active,
      parent: .project(parentProject.id)
    )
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

  // MARK: - Project status toggle (DO-95)

  @Test(
    "setProjectStatus(.onHold) on an active project writes one setProjectFields and the row materializes On Hold"
  ) func setProjectStatusToOnHoldWritesAndMaterializes() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let project = Project(title: "Run a 5k", status: .active)
    try insert(project)

    let model = SidebarModel()
    model.setProjectStatus(.onHold, for: project.id)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.projectStatus(.onHold)])

    let row = try #require(
      try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .onHold)
    #expect(model.errorMessage == nil)
  }

  @Test("setProjectStatus(.active) on an on-hold project reactivates it")
  func setProjectStatusToActiveReactivates() async throws {
    @Dependency(\.defaultDatabase) var database
    let project = Project(title: "Run a 5k", status: .onHold)
    try insert(project)

    let model = SidebarModel()
    model.setProjectStatus(.active, for: project.id)

    let row = try #require(
      try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .active)
    #expect(model.errorMessage == nil)
  }

  @Test("a project-status write failure surfaces errorMessage, doesn't throw")
  func setProjectStatusWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let project = Project(title: "Run a 5k", status: .active)
    try insert(project)

    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = SidebarModel()
      model.setProjectStatus(.onHold, for: project.id)
      #expect(model.errorMessage != nil)
    }
  }

  @Test("containerTree project rows carry projectID; area rows carry nil")
  func containerTreeCarriesProjectID() async throws {
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)

    let model = SidebarModel()
    try await model.load()

    let areaRow = try #require(model.containerTree.first { $0.kind == .area })
    let projectRow = try #require(model.containerTree.first { $0.kind == .project })
    #expect(areaRow.projectID == nil)
    #expect(projectRow.projectID == project.id)
  }

  // MARK: - Row identity (DO-22 selection)

  @Test("containerTree rows carry the ContainerNode a tap-to-select would target")
  func containerTreeRowsCarryNode() async throws {
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)

    let model = SidebarModel()
    try await model.load()

    let areaRow = try #require(model.containerTree.first { $0.kind == .area })
    let projectRow = try #require(model.containerTree.first { $0.kind == .project })
    #expect(areaRow.node == .area(area.id))
    #expect(projectRow.node == .project(project.id))
  }
}

/// DO-106: ``SyncIndicatorStatus`` is a pure function of the two raw fields —
/// no database, no dependencies — so this suite constructs it directly rather
/// than reusing the `SidebarModelTests` fixture machinery above.
@Suite struct SyncIndicatorStatusTests {
  @Test("no sync yet is gray with \"Not yet synced\"") func notYetSynced() {
    let status = SyncIndicatorStatus(lastWriteErrorMessage: nil, lastSyncedAt: nil)
    #expect(status == .notYetSynced)
    #expect(status.text == "Not yet synced")
    #expect(status.dotColor == .gray)
  }

  @Test("a completed sync with no error is green with \"Synced\"") func synced() {
    let status = SyncIndicatorStatus(lastWriteErrorMessage: nil, lastSyncedAt: Date())
    #expect(status == .synced)
    #expect(status.text == "Synced")
    #expect(status.dotColor == .green)
  }

  @Test("an outstanding write error is red with \"Write error\", even with no prior sync")
  func errorWithNoPriorSync() {
    let status = SyncIndicatorStatus(lastWriteErrorMessage: "boom", lastSyncedAt: nil)
    #expect(status == .writeError)
    #expect(status.text == "Write error")
    #expect(status.dotColor == .red)
  }

  @Test(
    "an outstanding write error outranks a prior successful sync — the dot reflects current status, not history"
  ) func errorOutranksPriorSuccess() {
    let status = SyncIndicatorStatus(lastWriteErrorMessage: "boom", lastSyncedAt: Date())
    #expect(status == .writeError)
    #expect(status.text == "Write error")
    #expect(status.dotColor == .red)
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
