import Dependencies
import DependenciesTestSupport
import Foundation
import SharedModels
import SharedUtilities
import Testing

@testable import UrgencyEngine

/// DO-42: `Availability.isAvailable` is a pure function of synced state plus
/// `now` — never stored, never synced. These tests exercise each of the PRD
/// §8.5 conjuncts (defer, blocking, ancestor-project/area status)
/// independently, plus the edge cases the wave-3 handoff flagged: a blocker
/// that has gone terminal (or vanished) no longer blocks, and `defer == now`
/// resolves as available.
@Suite(
  "Availability (DO-42)",
  .dependency(\.uuid, .incrementing),
  // `BlocksLink`'s default `createdAt` resolves through `currentDate()`
  // (`@Dependency(\.date)`) — pin it so link construction doesn't need an
  // explicit timestamp in every test.
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000)))
) struct AvailabilityTests {
  static let now = Date(timeIntervalSince1970: 1_000_000)

  // MARK: Defer date

  @Test("no defer date is available") func noDeferDateIsAvailable() {
    let action = Action(title: "bare", createdAt: Self.now)
    #expect(Availability.isAvailable(for: action, now: Self.now))
  }

  @Test("a future defer date is not yet available") func futureDeferIsUnavailable() {
    let action = Action(
      title: "later",
      deferDate: Self.now.addingTimeInterval(86400),
      createdAt: Self.now
    )
    #expect(!Availability.isAvailable(for: action, now: Self.now))
  }

  @Test("a past defer date is available") func pastDeferIsAvailable() {
    let action = Action(
      title: "earlier",
      deferDate: Self.now.addingTimeInterval(-86400),
      createdAt: Self.now
    )
    #expect(Availability.isAvailable(for: action, now: Self.now))
  }

  @Test("a defer date exactly equal to now is available (inclusive boundary)")
  func deferEqualToNowIsAvailable() {
    let action = Action(title: "on the dot", deferDate: Self.now, createdAt: Self.now)
    #expect(Availability.isAvailable(for: action, now: Self.now))
  }

  // MARK: Blocking

  @Test("a live, non-terminal action blocker makes the action unavailable")
  func liveNonTerminalActionBlockerBlocks() {
    let blocker = Action(title: "blocker", status: .toDo, createdAt: Self.now)
    let blocked = Action(title: "blocked", createdAt: Self.now)
    let link = BlocksLink(from: .action(blocker.id), to: .action(blocked.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: blocked),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(!available)
  }

  @Test("a terminal (done) action blocker no longer blocks")
  func terminalActionBlockerDoesNotBlock() {
    let blocker = Action(title: "finished", status: .done, createdAt: Self.now)
    let blocked = Action(title: "was blocked", createdAt: Self.now)
    let link = BlocksLink(from: .action(blocker.id), to: .action(blocked.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: blocked),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(available)
  }

  @Test("a cancelled action blocker no longer blocks") func cancelledActionBlockerDoesNotBlock() {
    let blocker = Action(title: "abandoned", status: .cancelled, createdAt: Self.now)
    let blocked = Action(title: "was blocked", createdAt: Self.now)
    let link = BlocksLink(from: .action(blocker.id), to: .action(blocked.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: blocked),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(available)
  }

  @Test("a vanished (tombstoned/unsynced) action blocker no longer blocks")
  func vanishedActionBlockerDoesNotBlock() {
    let blockerID = EntityID<Action>(rawValue: UUID())
    let blocked = Action(title: "was blocked", createdAt: Self.now)
    let link = BlocksLink(from: .action(blockerID), to: .action(blocked.id))

    // `actionsByID` deliberately omits `blockerID` — there is no cascade
    // delete yet (§8.10), so a tombstoned/unsynced blocker's link row can
    // still be "live" while the entity it names is gone.
    let available = Availability.isAvailable(
      for: UrgencyContext(action: blocked),
      now: Self.now,
      actionsByID: [:],
      blocksLinks: [link]
    )
    #expect(available)
  }

  @Test("a live, non-terminal project blocker makes the action unavailable")
  func liveNonTerminalProjectBlockerBlocks() {
    let blockerProject = Project(title: "gate", status: .active)
    let blocked = Action(title: "blocked", createdAt: Self.now)
    let link = BlocksLink(from: .project(blockerProject.id), to: .action(blocked.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: blocked, projectsByID: [blockerProject.id: blockerProject]),
      now: Self.now,
      blocksLinks: [link]
    )
    #expect(!available)
  }

  @Test("a terminal project blocker no longer blocks") func terminalProjectBlockerDoesNotBlock() {
    let blockerProject = Project(title: "wrapped up", status: .cancelled)
    let blocked = Action(title: "was blocked", createdAt: Self.now)
    let link = BlocksLink(from: .project(blockerProject.id), to: .action(blocked.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: blocked, projectsByID: [blockerProject.id: blockerProject]),
      now: Self.now,
      blocksLinks: [link]
    )
    #expect(available)
  }

  @Test("a blocks-link naming a different action is irrelevant") func unrelatedBlockDoesNotApply() {
    let blocker = Action(title: "blocker", status: .toDo, createdAt: Self.now)
    let bystander = Action(title: "bystander", createdAt: Self.now)
    let someoneElse = EntityID<Action>(rawValue: UUID())
    let link = BlocksLink(from: .action(blocker.id), to: .action(someoneElse))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: bystander),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(available)
  }

  // MARK: `Action → Project` block propagation (PRD §8.5's "single dependency
  // primitive": "this one task blocks the rest" is expressed as a single
  // Action → Project block, so every action under the blocked project —
  // filed directly or through a sub-project — is unavailable while the
  // blocker is live and non-terminal.)

  @Test("an action blocking its own project makes every sibling action unavailable")
  func actionBlockingParentProjectBlocksSiblings() {
    let project = Project(title: "P", status: .active)
    let blocker = Action(title: "X (blocks the project)", status: .toDo, createdAt: Self.now)
    let sibling = Action(title: "Y", parent: .project(project.id), createdAt: Self.now)
    let link = BlocksLink(from: .action(blocker.id), to: .project(project.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: sibling, projectsByID: [project.id: project]),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(!available)
  }

  @Test(
    "an action blocking a project blocks actions in a sub-project too (propagates transitively)"
  ) func actionBlockingParentProjectBlocksSubProjectActions() {
    let parent = Project(title: "P", status: .active)
    let sub = Project(title: "Q", status: .active, parent: .project(parent.id))
    let blocker = Action(title: "X (blocks P)", status: .toDo, createdAt: Self.now)
    let deep = Action(title: "Y (under Q, under P)", parent: .project(sub.id), createdAt: Self.now)
    let link = BlocksLink(from: .action(blocker.id), to: .project(parent.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: deep, projectsByID: [parent.id: parent, sub.id: sub]),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(!available)
  }

  @Test("a terminal blocker on the project releases the propagated block")
  func terminalBlockerOnProjectReleasesSiblings() {
    let project = Project(title: "P", status: .active)
    let blocker = Action(title: "X (done)", status: .done, createdAt: Self.now)
    let sibling = Action(title: "Y", parent: .project(project.id), createdAt: Self.now)
    let link = BlocksLink(from: .action(blocker.id), to: .project(project.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(action: sibling, projectsByID: [project.id: project]),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(available)
  }

  @Test("a project blocking another project also propagates to the blocked project's actions")
  func projectBlockingProjectPropagates() {
    let blockerProject = Project(title: "Gate", status: .active)
    let blockedProject = Project(title: "Gated", status: .active)
    let deep = Action(title: "Y", parent: .project(blockedProject.id), createdAt: Self.now)
    let link = BlocksLink(from: .project(blockerProject.id), to: .project(blockedProject.id))

    let available = Availability.isAvailable(
      for: UrgencyContext(
        action: deep,
        projectsByID: [blockerProject.id: blockerProject, blockedProject.id: blockedProject]
      ),
      now: Self.now,
      blocksLinks: [link]
    )
    #expect(!available)
  }

  // MARK: Ancestor project/area status

  @Test("an on-hold ancestor project makes the action unavailable")
  func onHoldAncestorProjectUnavailable() {
    let project = Project(title: "paused", status: .onHold)
    let action = Action(title: "filed", parent: .project(project.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: action, projectsByID: [project.id: project]),
      now: Self.now
    )
    #expect(!available)
  }

  @Test("an on-hold ancestor area makes the action unavailable")
  func onHoldAncestorAreaUnavailable() {
    let area = Area(title: "paused area", status: .onHold)
    let action = Action(title: "filed", parent: .area(area.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: action, areasByID: [area.id: area]),
      now: Self.now
    )
    #expect(!available)
  }

  @Test("a retired ancestor area makes the action unavailable")
  func retiredAncestorAreaUnavailable() {
    let area = Area(title: "retired area", status: .retired)
    let action = Action(title: "filed", parent: .area(area.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: action, areasByID: [area.id: area]),
      now: Self.now
    )
    #expect(!available)
  }

  @Test("an Active project under an On Hold area is unavailable (DO-112: area status gates too)")
  func activeProjectUnderOnHoldAreaUnavailable() {
    let area = Area(title: "on hold area", status: .onHold)
    let project = Project(title: "active project", status: .active, parent: .area(area.id))
    let action = Action(title: "deep", parent: .project(project.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(
        action: action,
        areasByID: [area.id: area],
        projectsByID: [project.id: project]
      ),
      now: Self.now
    )
    #expect(!available)
  }

  @Test("a fully-Active chain (project under area) is available") func fullyActiveChainAvailable() {
    let area = Area(title: "active area", status: .active)
    let project = Project(title: "active project", status: .active, parent: .area(area.id))
    let action = Action(title: "deep", parent: .project(project.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(
        action: action,
        areasByID: [area.id: area],
        projectsByID: [project.id: project]
      ),
      now: Self.now
    )
    #expect(available)
  }

  @Test("a missing (tombstoned/unsynced) ancestor project gates the action out")
  func missingAncestorProjectUnavailable() {
    let missingID = EntityID<Project>(rawValue: UUID())
    let action = Action(title: "orphaned", parent: .project(missingID), createdAt: Self.now)

    let available = Availability.isAvailable(for: UrgencyContext(action: action), now: Self.now)
    #expect(!available)
  }

  @Test("a corrupt ancestor cycle gates the action out without hanging")
  func ancestorCycleUnavailableWithoutHanging() {
    let idA = EntityID<Project>(rawValue: UUID())
    let idB = EntityID<Project>(rawValue: UUID())
    let projectA = Project(id: idA, title: "A", status: .active, parent: .project(idB))
    let projectB = Project(id: idB, title: "B", status: .active, parent: .project(idA))
    let action = Action(title: "cycled", parent: .project(idA), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: action, projectsByID: [idA: projectA, idB: projectB]),
      now: Self.now
    )
    #expect(!available)
  }

  @Test("a Triage capture with no parent has nothing to gate it and is available")
  func parentlessTriageAvailable() {
    let action = Action(title: "captured", status: .triage, createdAt: Self.now)
    #expect(Availability.isAvailable(for: action, now: Self.now))
  }

  // MARK: DO-116 — an ancestor project's own deferDate gates descendants

  @Test(
    "a future-deferred Active project hides its own direct action (DO-116 — matches deferDate's doc comment)"
  ) func futureDeferredAncestorProjectHidesDirectAction() {
    let project = Project(
      title: "next quarter",
      status: .active,
      deferDate: Self.now.addingTimeInterval(86400)
    )
    let action = Action(title: "filed", parent: .project(project.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: action, projectsByID: [project.id: project]),
      now: Self.now
    )
    #expect(!available)
  }

  @Test("a past-deferred Active project does NOT hide its action (defer already passed)")
  func pastDeferredAncestorProjectDoesNotHideAction() {
    let project = Project(
      title: "already started",
      status: .active,
      deferDate: Self.now.addingTimeInterval(-86400)
    )
    let action = Action(title: "filed", parent: .project(project.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: action, projectsByID: [project.id: project]),
      now: Self.now
    )
    #expect(available)
  }

  @Test(
    "an ancestor project deferred exactly to now is available (inclusive boundary, matches the action-level rule)"
  ) func ancestorProjectDeferEqualToNowIsAvailable() {
    let project = Project(title: "on the dot", status: .active, deferDate: Self.now)
    let action = Action(title: "filed", parent: .project(project.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: action, projectsByID: [project.id: project]),
      now: Self.now
    )
    #expect(available)
  }

  @Test(
    "a future-deferred grandparent project hides a deep action through an undeferred sub-project (nested chain propagates)"
  ) func futureDeferredGrandparentProjectHidesDeepAction() {
    let grandparent = Project(
      title: "deferred parent",
      status: .active,
      deferDate: Self.now.addingTimeInterval(86400)
    )
    let sub = Project(title: "sub", status: .active, parent: .project(grandparent.id))
    let deep = Action(title: "deep", parent: .project(sub.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(action: deep, projectsByID: [grandparent.id: grandparent, sub.id: sub]),
      now: Self.now
    )
    #expect(!available)
  }

  @Test(
    "a fully-Active area/project chain (no deferDate anywhere) is unaffected by the DO-116 change"
  ) func areaHasNoDeferDateToGateOn() {
    // Area carries no deferDate field at all (see its doc comment), so the
    // DO-116 ruling only ever touches the project branch of the walk — this
    // is the pre-existing "fully-Active chain" case, re-asserted here as a
    // regression guard against the ruling accidentally reaching Area.
    let area = Area(title: "active area", status: .active)
    let project = Project(title: "active project", status: .active, parent: .area(area.id))
    let action = Action(title: "deep", parent: .project(project.id), createdAt: Self.now)

    let available = Availability.isAvailable(
      for: UrgencyContext(
        action: action,
        areasByID: [area.id: area],
        projectsByID: [project.id: project]
      ),
      now: Self.now
    )
    #expect(available)
  }
}
