import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import DatabaseClient
@testable import ListFeature
@testable import PlanningFeature

/// The suite's pinned clock. File-scope (not a static member of the suite)
/// because a `@Suite` attribute referencing its own type's static member is a
/// circular macro reference.
private let planningTestNow = Date(timeIntervalSince1970: 1_000_000)
private let planningTestFuture = planningTestNow.addingTimeInterval(86_400)

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(planningTestNow)),
  .dependencies { try $0.bootstrapDatabase() }
) struct PlanningFeatureTests {

  // MARK: Tree shape

  @Test("an empty store yields no rows") func emptyStore() async throws {
    let model = PlanningModel()
    try await model.load()
    #expect(model.rows.isEmpty)
  }

  @Test("the outline nests areas, projects, and actions with increasing depth")
  func nestsWithDepth() async throws {
    @Dependency(\.defaultDatabase) var database
    let health = Area(title: "Health")
    let fitness = Project(title: "Fitness", status: .active, parent: .area(health.id))
    let run = Action(title: "Go for a run", status: .toDo, parent: .project(fitness.id))

    try await database.write { db in
      try upsert(db, health)
      try upsert(db, fitness)
      try upsert(db, run)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(
      model.rows.map { ($0.content.testTitle, $0.depth) }.map { "\($0.0)@\($0.1)" } == [
        "Health@0", "Fitness@1", "Go for a run@2",
      ]
    )
  }

  @Test("areas sort before projects, and both before actions, within a container")
  func siblingOrder() async throws {
    @Dependency(\.defaultDatabase) var database
    let home = Area(title: "Home")
    let subArea = Area(title: "Kitchen", parent: home.id)
    let project = Project(title: "Remodel", status: .active, parent: .area(home.id))
    let action = Action(title: "Buy paint", status: .toDo, parent: .area(home.id))

    try await database.write { db in
      try upsert(db, home)
      try upsert(db, project)
      try upsert(db, action)
      try upsert(db, subArea)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(model.rows.map { $0.content.testTitle } == ["Home", "Kitchen", "Remodel", "Buy paint"])
  }

  @Test("collapsing a container hides its descendants but keeps the container row")
  func collapseHidesDescendants() async throws {
    @Dependency(\.defaultDatabase) var database
    let health = Area(title: "Health")
    let action = Action(title: "Stretch", status: .toDo, parent: .area(health.id))
    try await database.write { db in
      try upsert(db, health)
      try upsert(db, action)
    }

    let model = PlanningModel()
    try await model.load()
    #expect(model.rows.count == 2)

    model.toggleExpansion(.area(health.id))
    #expect(model.rows.map { $0.content.testTitle } == ["Health"])
    #expect(model.rows.first?.isExpanded == false)
    #expect(model.rows.first?.hasChildren == true)
  }

  // MARK: Available lens

  @Test("the Available lens prunes excluded actions and now-empty containers")
  func availableLensPrunes() async throws {
    @Dependency(\.defaultDatabase) var database
    let health = Area(title: "Health")
    let backlogProject = Project(title: "Someday", status: .active, parent: .area(health.id))
    let backlog = Action(
      title: "Learn to ski",
      status: .backlog,
      parent: .project(backlogProject.id)
    )
    let ready = Action(title: "Stretch", status: .toDo, parent: .area(health.id))

    try await database.write { db in
      try upsert(db, health)
      try upsert(db, backlogProject)
      try upsert(db, backlog)
      try upsert(db, ready)
    }

    let model = PlanningModel()
    try await model.load()

    // All shows the whole structure.
    #expect(
      Set(model.rows.map { $0.content.testTitle }) == [
        "Health", "Someday", "Learn to ski", "Stretch",
      ]
    )

    model.filter = .available
    // The backlog action and its now-empty project drop; the ready action and
    // its still-populated area stay.
    #expect(model.rows.map { $0.content.testTitle } == ["Health", "Stretch"])
  }

  // MARK: Engagement verdicts

  @Test("an available To-do action shows a live urgency score") func availableShowsScore()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let action = Action(title: "Ship it", status: .toDo, parent: .area(area.id))
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, action)
    }

    let model = PlanningModel()
    try await model.load()

    let engagement = try #require(model.actionEngagement(titled: "Ship it"))
    #expect(engagement.testScore != nil)
  }

  @Test("a deferred To-do action is excluded with a defers reason") func deferredExcluded()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let action = Action(
      title: "Later",
      status: .toDo,
      parent: .area(area.id),
      deferDate: planningTestFuture
    )
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, action)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(
      model.actionEngagement(titled: "Later") == .excluded(.deferred(until: planningTestFuture))
    )
  }

  @Test("a Backlog action is excluded with a status reason") func backlogExcluded() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let action = Action(title: "Someday", status: .backlog, parent: .area(area.id))
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, action)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(model.actionEngagement(titled: "Someday") == .excluded(.notEngageStatus(.backlog)))
  }

  @Test("a To-do action under an on-hold project is excluded as an inactive ancestor")
  func inactiveAncestorExcluded() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let onHold = Project(title: "Paused", status: .onHold, parent: .area(area.id))
    let action = Action(title: "Blocked by hold", status: .toDo, parent: .project(onHold.id))
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, onHold)
      try upsert(db, action)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(model.actionEngagement(titled: "Blocked by hold") == .excluded(.inactiveAncestor))
  }

  @Test(
    "DO-116: a To-do action under an Active-but-future-deferred project is excluded with an ancestorDeferred reason, not the generic Paused caption"
  ) func ancestorDeferredExcluded() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let deferred = Project(
      title: "Next quarter",
      status: .active,
      parent: .area(area.id),
      deferDate: planningTestFuture
    )
    let action = Action(title: "Waits on the project", status: .toDo, parent: .project(deferred.id))
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, deferred)
      try upsert(db, action)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(
      model.actionEngagement(titled: "Waits on the project")
        == .excluded(.ancestorDeferred(until: planningTestFuture))
    )

    // Same predicate the Available lens prunes by — DO-116's gate change
    // reaches the tree-prune path Engage's default view relies on, not just
    // the caption.
    model.filter = .available
    #expect(!model.rows.map { $0.content.testTitle }.contains("Waits on the project"))
  }

  @Test("an action whose parent no longer resolves is surfaced as a top-level orphan, not dropped")
  func orphanedActionSurfaced() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let goneProject = Project(title: "Deleted", status: .active, parent: .area(area.id))
    let orphan = Action(title: "Stranded", status: .toDo, parent: .project(goneProject.id))
    try await database.write { db in
      try upsert(db, area)
      // The parent project's row is tombstoned, so it drops out of
      // ProjectRecord.live while the action still names it as parent — the
      // mid-cascade window the finding describes.
      try ProjectRecord.upsert { ProjectRecord(goneProject, tombstoned: true) }.execute(db)
      try upsert(db, orphan)
    }

    let model = PlanningModel()
    try await model.load()

    // Surfaced as a top-level orphan under All rather than silently omitted.
    #expect(model.actionEngagement(titled: "Stranded") == .excluded(.parentMissing))
    let orphanRow = try #require(model.rows.first { $0.content.testTitle == "Stranded" })
    #expect(orphanRow.depth == 0)

    // ...and, being excluded, it drops under the Available lens like any other
    // non-engage-visible leaf.
    model.filter = .available
    #expect(model.actionEngagement(titled: "Stranded") == nil)
  }

  @Test("a blocked To-do action names its live blocker") func blockedNamesBlocker() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let blocker = Action(title: "Draft the spec", status: .toDo, parent: .area(area.id))
    let blocked = Action(title: "Build the thing", status: .toDo, parent: .area(area.id))
    let link = BlocksLink(from: .action(blocker.id), to: .action(blocked.id))
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, blocker)
      try upsert(db, blocked)
      try BlocksLinkRecord.upsert { BlocksLinkRecord(link) }.execute(db)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(
      model.actionEngagement(titled: "Build the thing") == .excluded(.blocked(by: "Draft the spec"))
    )
  }

  @Test(
    "a completed blocker no longer counts: an on-hold-ancestor action reads as paused, not blocked"
  ) func completedBlockerDoesNotMaskInactiveAncestor() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    let onHold = Project(title: "Paused", status: .onHold, parent: .area(area.id))
    // The blocker has completed, but its BlocksLink row is deliberately left
    // live (no cascade-delete for links) — the terminality rule is what must
    // stop it counting.
    let blocker = Action(title: "Draft the spec", status: .done, parent: .area(area.id))
    let blocked = Action(title: "Build the thing", status: .toDo, parent: .project(onHold.id))
    let link = BlocksLink(from: .action(blocker.id), to: .action(blocked.id))
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, onHold)
      try upsert(db, blocker)
      try upsert(db, blocked)
      try BlocksLinkRecord.upsert { BlocksLinkRecord(link) }.execute(db)
    }

    let model = PlanningModel()
    try await model.load()

    // The real reason is the on-hold ancestor; the resolved blocker must not
    // hijack the caption the way link-existence alone would.
    #expect(model.actionEngagement(titled: "Build the thing") == .excluded(.inactiveAncestor))
  }

  @Test("with one resolved and one live blocker, the caption names the live blocker")
  func namesTheStillActiveBlocker() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Work")
    // The resolved blocker's link is created EARLIER, so a first-chronological
    // pick that ignores terminality would wrongly name it.
    let resolved = Action(title: "Already done", status: .done, parent: .area(area.id))
    let live = Action(title: "Still pending", status: .toDo, parent: .area(area.id))
    let blocked = Action(title: "Build the thing", status: .toDo, parent: .area(area.id))
    let resolvedLink = BlocksLink(
      from: .action(resolved.id),
      to: .action(blocked.id),
      createdAt: planningTestNow
    )
    let liveLink = BlocksLink(
      from: .action(live.id),
      to: .action(blocked.id),
      createdAt: planningTestNow.addingTimeInterval(60)
    )
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, resolved)
      try upsert(db, live)
      try upsert(db, blocked)
      try BlocksLinkRecord.upsert { BlocksLinkRecord(resolvedLink) }.execute(db)
      try BlocksLinkRecord.upsert { BlocksLinkRecord(liveLink) }.execute(db)
    }

    let model = PlanningModel()
    try await model.load()

    #expect(
      model.actionEngagement(titled: "Build the thing") == .excluded(.blocked(by: "Still pending"))
    )
  }

  // MARK: Parity with Engage

  @Test(
    "a Planning row's urgency score matches ListModel's engage-row urgency for the same world — one scorer, two surfaces"
  ) func scoreParityWithEngage() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health", urgencyCoefficient: 3)
    let project = Project(title: "Fitness", status: .active, parent: .area(area.id))
    // Dates so the due and planned terms actually contribute — otherwise a
    // transposition among the coefficient-config knobs couldn't move the score.
    let action = Action(
      title: "Run",
      status: .toDo,
      priority: .high,
      parent: .project(project.id),
      dueDate: planningTestNow.addingTimeInterval(2 * 86_400),
      plannedDate: planningTestNow
    )
    // DISTINCT non-default values on every coefficient-config knob: equal or
    // single-field overrides would let a due<->planned (etc.) transposition in
    // one of the two duplicated scorer constructions still produce a matching
    // score. A custom .high priority coefficient exercises the PriorityTerm
    // merge too. This is what makes the parity assertion below detect drift in
    // WHICH snapshot field each construction reads, not just that both fall
    // back to identical engine defaults.
    try seedCoefficientConfig(
      dueCoefficient: 0.9,
      plannedCoefficient: 2.5,
      plannedBaseBoost: 4,
      plannedGrowthPerDay: 0.75,
      plannedCap: 12,
      triageModifierCoefficient: 7,
      blockingMagnitudeCoefficient: 6
    )
    try seedCoefficient(priority: .high, value: 4)
    try await database.write { db in
      try upsert(db, area)
      try upsert(db, project)
      try upsert(db, action)
    }

    let planning = PlanningModel()
    try await planning.load()
    let listModel = ListModel()
    try await listModel.load()

    let planningScore = try requireScore(model: planning, titled: "Run")
    #expect(planningScore == listModel.urgency(for: action))
    // Guard against the parity holding only because both dropped the same
    // input: Health's coefficient (3) must actually reach the score.
    #expect(planningScore > 0)
  }
}

@MainActor private func seedCoefficientConfig(
  dueCoefficient: Double? = nil,
  plannedCoefficient: Double? = nil,
  plannedBaseBoost: Double? = nil,
  plannedGrowthPerDay: Double? = nil,
  plannedCap: Double? = nil,
  triageModifierCoefficient: Double? = nil,
  blockingMagnitudeCoefficient: Double? = nil
) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try CoefficientConfigRecord.upsert {
      CoefficientConfigRecord(
        dueCoefficient: dueCoefficient,
        plannedCoefficient: plannedCoefficient,
        plannedBaseBoost: plannedBaseBoost,
        plannedGrowthPerDay: plannedGrowthPerDay,
        plannedCap: plannedCap,
        triageModifierCoefficient: triageModifierCoefficient,
        blockingMagnitudeCoefficient: blockingMagnitudeCoefficient
      )
    }.execute(db)
  }
}

@MainActor private func seedCoefficient(priority: Priority, value: Double) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try CoefficientRecord.upsert { CoefficientRecord(priority: priority, value: value) }.execute(db)
  }
}

// MARK: - Test helpers

private func upsert(_ db: Database, _ area: Area) throws {
  try AreaRecord.upsert { AreaRecord(area) }.execute(db)
}

private func upsert(_ db: Database, _ project: Project) throws {
  try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
}

private func upsert(_ db: Database, _ action: Action) throws {
  try ActionRecord.upsert { ActionRecord(action) }.execute(db)
}

extension PlanningRowContent {
  fileprivate var testTitle: String {
    switch self {
    case .area(let area): return area.title
    case .project(let project): return project.title
    case .action(let action, _): return action.title
    }
  }
}

extension ActionEngagement {
  fileprivate var testScore: Double? {
    if case .engageVisible(let score) = self { return score }
    return nil
  }
}

extension PlanningModel {
  /// The engagement verdict of the (assumed unique) action row with `title`,
  /// or `nil` if no such row is present in the current `rows`.
  fileprivate func actionEngagement(titled title: String) -> ActionEngagement? {
    for row in rows {
      if case .action(let action, let engagement) = row.content, action.title == title {
        return engagement
      }
    }
    return nil
  }
}

@MainActor private func requireScore(model: PlanningModel, titled title: String) throws -> Double {
  let engagement = try #require(model.actionEngagement(titled: title))
  return try #require(engagement.testScore)
}
