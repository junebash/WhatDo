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
@testable import DatabaseClient

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct ContainerCreateModelTests
{
  @Test("a blank or whitespace-only title cannot be created") func blankTitleCannotCreate()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = ContainerCreateModel(kind: .area)
    model.title = "   "

    #expect(model.canCreate == false)
    #expect(model.create() == nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("creating an Area writes a top-level, active Area and returns its ActionParent")
  func createAreaWritesActiveTopLevelArea() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = ContainerCreateModel(kind: .area)
    model.title = "Health"

    let created = model.create()

    let mutation = try #require(try databaseClient.pendingMutations().first)
    guard case .createArea(let area) = mutation.operation else {
      Issue.record("expected a createArea mutation")
      return
    }
    #expect(area.title == "Health")
    #expect(area.status == .active)
    #expect(area.parent == nil)
    #expect(created == .area(area.id))
  }

  @Test("creating a Project writes a top-level, on-hold Project and returns its ActionParent")
  func createProjectWritesOnHoldTopLevelProject() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = ContainerCreateModel(kind: .project)
    model.title = "Q3 launch"

    let created = model.create()

    let mutation = try #require(try databaseClient.pendingMutations().first)
    guard case .createProject(let project) = mutation.operation else {
      Issue.record("expected a createProject mutation")
      return
    }
    #expect(project.title == "Q3 launch")
    // New projects default to on-hold (SharedModels/Project) until DO-95's
    // toggle activates them — not a DO-93 override.
    #expect(project.status == .onHold)
    #expect(project.parent == nil)
    #expect(created == .project(project.id))
  }

  @Test("create trims surrounding whitespace from the title") func createTrimsWhitespace()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = ContainerCreateModel(kind: .area)
    model.title = "  Finances  "

    #expect(model.create() != nil)

    let mutation = try #require(try databaseClient.pendingMutations().first)
    guard case .createArea(let area) = mutation.operation else {
      Issue.record("expected a createArea mutation")
      return
    }
    #expect(area.title == "Finances")
  }

  @Test("a successful create clears the draft") func successfulCreateClearsDraft() async throws {
    let model = ContainerCreateModel(kind: .area)
    model.title = "Health"
    #expect(model.create() != nil)
    #expect(model.title.isEmpty)
    #expect(model.errorMessage == nil)
  }

  @Test("a write failure surfaces inline and preserves the draft") func writeFailurePreservesDraft()
    async throws
  {
    struct SomeError: Error {}
    try await withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = ContainerCreateModel(kind: .project)
      model.title = "Doomed project"

      #expect(model.create() == nil)
      #expect(model.errorMessage != nil)
      #expect(model.title == "Doomed project")
    }
  }

  @Test("a successful create clears a prior failure's error message")
  func successfulCreateClearsPriorError() async throws {
    struct SomeError: Error {}
    let shouldFail = LockIsolated(true)
    try await withDependencies {
      $0.syncEngine.write = { _ in if shouldFail.value { throw SomeError() } }
    } operation: {
      let model = ContainerCreateModel(kind: .area)
      model.title = "Health"

      #expect(model.create() == nil)
      #expect(model.errorMessage != nil)

      shouldFail.setValue(false)
      model.title = "Health"
      #expect(model.create() != nil)
      #expect(model.errorMessage == nil)
    }
  }

  @Test("a second create after a successful one is a structural no-op") func doubleCreateIsNoOp()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = ContainerCreateModel(kind: .area)
    model.title = "Health"

    #expect(model.create() != nil)
    #expect(model.title.isEmpty)
    #expect(model.canCreate == false)
    #expect(model.create() == nil)

    #expect(try databaseClient.pendingMutations().count == 1)
  }

  // --- The load-bearing "prove DO-28's motion works today" integration test.
  // Exercises create → file-into → item leaves Triage against the materialized
  // store, since that is the exact composition DO-28's clarify write performs.
  @Test(
    "a freshly created Area can immediately receive a filed Triage action, moving it out of Triage")
  func newContainerCanImmediatelyFileAnAction() async throws {
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.syncEngine) var syncEngine

    // Seed a Triage action the way CaptureFeature would.
    let action = Action(title: "Book physical")
    try syncEngine.write(.create(action))

    // DO-93 half: create the container.
    let containerModel = ContainerCreateModel(kind: .area)
    containerModel.title = "Health"
    let parent = try #require(containerModel.create())

    // DO-28 half, exercised directly (no ClarifyModel exists yet): file the
    // action into the just-created container, writing BOTH parent and status
    // in one batch — assigning a parent does not by itself clear Triage.
    try syncEngine.write(.setActionFields(action.id, [.parent(parent), .status(.backlog)]))

    // Read back the MATERIALIZED row (not the log entry) to prove the write
    // took effect — the DatabaseClientTests read-back idiom.
    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) })
    #expect(row.status == .backlog)
    #expect(row.status != .triage)
    #expect(row.parent == parent)
  }
}
