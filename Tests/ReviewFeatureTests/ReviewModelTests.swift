import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import DatabaseClient
@testable import ReviewFeature

/// The suite's pinned clock. File-scope (not a static member) because a
/// `@Suite` attribute referencing its own type's static member is a circular
/// macro reference.
private let reviewTestNow = Date(timeIntervalSince1970: 1_000_000)
private let reviewTestPast = reviewTestNow.addingTimeInterval(-86_400)
private let reviewTestFuture = reviewTestNow.addingTimeInterval(86_400)

/// DO-25: the passive needs-review set and its badge count, derived from the
/// live area/project records through the shared `needsReview` predicate.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(reviewTestNow)),
  .dependencies { try $0.bootstrapDatabase() }
) struct ReviewModelTests {
  @Test("an empty store has nothing due") func emptyStore() async throws {
    let model = ReviewModel()
    try await model.load()
    #expect(model.dueNodes.isEmpty)
    #expect(model.dueCount == 0)
  }

  @Test("only scheduled, past-due, non-terminal nodes are due") func dueFilter() async throws {
    @Dependency(\.defaultDatabase) var database
    let dueArea = Area(title: "Health", status: .active, reviewDate: reviewTestPast)
    let dueProject = Project(title: "Kitchen", status: .active, reviewDate: reviewTestPast)
    let futureProject = Project(title: "Later", status: .active, reviewDate: reviewTestFuture)
    let unscheduled = Area(title: "Finances", status: .active)
    let terminalProject = Project(title: "Shipped", status: .done, reviewDate: reviewTestPast)

    try await database.write { db in
      try upsert(db, dueArea)
      try upsert(db, dueProject)
      try upsert(db, futureProject)
      try upsert(db, unscheduled)
      try upsert(db, terminalProject)
    }

    let model = ReviewModel()
    try await model.load()

    #expect(Set(model.dueNodes.map(\.title)) == ["Health", "Kitchen"])
    #expect(model.dueCount == 2)
  }

  @Test("due nodes are ordered most-overdue first") func overdueOrdering() async throws {
    @Dependency(\.defaultDatabase) var database
    let recent = Project(
      title: "Recent",
      status: .active,
      reviewDate: reviewTestNow.addingTimeInterval(-3_600)
    )
    let ancient = Area(
      title: "Ancient",
      status: .active,
      reviewDate: reviewTestNow.addingTimeInterval(-864_000)
    )

    try await database.write { db in
      try upsert(db, recent)
      try upsert(db, ancient)
    }

    let model = ReviewModel()
    try await model.load()

    #expect(model.dueNodes.map(\.title) == ["Ancient", "Recent"])
  }

  @Test("allNodes lists every reviewable container, due or not") func allNodesListsEverything()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    try await database.write { db in
      try upsert(db, Area(title: "Health", status: .active))
      try upsert(db, Project(title: "Kitchen", status: .active, reviewDate: reviewTestFuture))
    }

    let model = ReviewModel()
    try await model.load()

    #expect(Set(model.allNodes.map(\.title)) == ["Health", "Kitchen"])
    #expect(model.dueNodes.isEmpty)
  }

  @Test(
    "configurableNodes excludes terminal (Done/Cancelled/Retired) nodes, which needsReview permanently excludes and would otherwise be silently inert to configure"
  ) func configurableNodesExcludesTerminal() async throws {
    @Dependency(\.defaultDatabase) var database
    try await database.write { db in
      try upsert(db, Area(title: "Health", status: .active))
      try upsert(db, Project(title: "Shipped", status: .done))
      try upsert(db, Area(title: "Retired area", status: .retired))
    }

    let model = ReviewModel()
    try await model.load()

    // allNodes (session/lookup resolution) still lists every live container,
    // terminal or not.
    #expect(Set(model.allNodes.map(\.title)) == ["Health", "Shipped", "Retired area"])
    // configurableNodes (the config editor's list) drops the terminal ones.
    #expect(model.configurableNodes.map(\.title) == ["Health"])
  }
}

// MARK: - Test helpers

private func upsert(_ db: Database, _ area: Area) throws {
  try AreaRecord.upsert { AreaRecord(area) }.execute(db)
}

private func upsert(_ db: Database, _ project: Project) throws {
  try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
}
