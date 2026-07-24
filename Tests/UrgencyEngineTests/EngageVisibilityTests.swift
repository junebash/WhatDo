import Dependencies
import DependenciesTestSupport
import Foundation
import SharedModels
import SharedUtilities
import Testing

@testable import UrgencyEngine

/// DO-41: `EngageVisibility.isVisible` layers the status axis (and the
/// `includeInbox` escape hatch) on top of ``Availability``. DO-112's
/// acceptance case — an Active project under an On Hold/Retired area must
/// NOT be visible — is the primary regression target here; the rest cover
/// each axis this predicate composes.
@Suite(
  "EngageVisibility (DO-41/DO-112)",
  .dependency(\.uuid, .incrementing),
  // `BlocksLink`'s default `createdAt` resolves through `currentDate()`
  // (`@Dependency(\.date)`) — pin it so link construction doesn't need an
  // explicit timestamp in every test.
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000)))
) struct EngageVisibilityTests {
  static let now = Date(timeIntervalSince1970: 1_000_000)

  @Test("a To Do, available action is visible") func toDoAvailableIsVisible() {
    let action = Action(title: "ready", status: .toDo, createdAt: Self.now)
    #expect(EngageVisibility.isVisible(for: action, now: Self.now))
  }

  @Test("a Backlog action is never visible, even when otherwise available")
  func backlogIsNotVisible() {
    let action = Action(title: "someday", status: .backlog, createdAt: Self.now)
    #expect(!EngageVisibility.isVisible(for: action, now: Self.now))
  }

  @Test("Done/Cancelled actions are never visible") func terminalIsNotVisible() {
    for status: ActionStatusCategory in [.done, .cancelled] {
      let action = Action(title: "finished", status: status, createdAt: Self.now)
      #expect(!EngageVisibility.isVisible(for: action, now: Self.now))
    }
  }

  @Test("a Triage action is hidden by the default predicate (includeInbox: false)")
  func triageHiddenByDefault() {
    let action = Action(title: "captured", status: .triage, createdAt: Self.now)
    #expect(!EngageVisibility.isVisible(for: action, now: Self.now))
  }

  @Test("a Triage action is shown when includeInbox opts in") func triageShownWithIncludeInbox() {
    let action = Action(title: "captured", status: .triage, createdAt: Self.now)
    #expect(EngageVisibility.isVisible(for: action, now: Self.now, includeInbox: true))
  }

  @Test("includeInbox does not admit a Triage action that is otherwise unavailable")
  func includeInboxStillRespectsAvailability() {
    let futureDefer = Self.now.addingTimeInterval(86400)
    let action = Action(
      title: "captured, deferred",
      status: .triage,
      deferDate: futureDefer,
      createdAt: Self.now
    )
    #expect(!EngageVisibility.isVisible(for: action, now: Self.now, includeInbox: true))
  }

  @Test("a future-deferred To Do action is not visible") func deferredToDoNotVisible() {
    let action = Action(
      title: "later",
      status: .toDo,
      deferDate: Self.now.addingTimeInterval(86400),
      createdAt: Self.now
    )
    #expect(!EngageVisibility.isVisible(for: action, now: Self.now))
  }

  @Test("a blocked To Do action is not visible") func blockedToDoNotVisible() {
    let blocker = Action(title: "blocker", status: .toDo, createdAt: Self.now)
    let blocked = Action(title: "blocked", status: .toDo, createdAt: Self.now)
    let link = BlocksLink(from: .action(blocker.id), to: .action(blocked.id))

    let visible = EngageVisibility.isVisible(
      for: UrgencyContext(action: blocked),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(!visible)
  }

  @Test("an action blocking its own project (PRD's single dependency primitive) is not visible")
  func actionBlockingOwnProjectNotVisible() {
    let project = Project(title: "P", status: .active)
    let blocker = Action(title: "blocker", status: .toDo, createdAt: Self.now)
    let sibling = Action(
      title: "sibling",
      status: .toDo,
      parent: .project(project.id),
      createdAt: Self.now
    )
    let link = BlocksLink(from: .action(blocker.id), to: .project(project.id))

    let visible = EngageVisibility.isVisible(
      for: UrgencyContext(action: sibling, projectsByID: [project.id: project]),
      now: Self.now,
      actionsByID: [blocker.id: blocker],
      blocksLinks: [link]
    )
    #expect(!visible)
  }

  @Test("DO-112: an Active project under an On Hold area is not visible")
  func activeProjectUnderOnHoldAreaNotVisible() {
    let area = Area(title: "on hold area", status: .onHold)
    let project = Project(title: "active project", status: .active, parent: .area(area.id))
    let action = Action(
      title: "deep",
      status: .toDo,
      parent: .project(project.id),
      createdAt: Self.now
    )

    let visible = EngageVisibility.isVisible(
      for: UrgencyContext(
        action: action,
        areasByID: [area.id: area],
        projectsByID: [project.id: project]
      ),
      now: Self.now
    )
    #expect(!visible)
  }

  @Test("DO-112: an Active project under a Retired area is not visible")
  func activeProjectUnderRetiredAreaNotVisible() {
    let area = Area(title: "retired area", status: .retired)
    let project = Project(title: "active project", status: .active, parent: .area(area.id))
    let action = Action(
      title: "deep",
      status: .toDo,
      parent: .project(project.id),
      createdAt: Self.now
    )

    let visible = EngageVisibility.isVisible(
      for: UrgencyContext(
        action: action,
        areasByID: [area.id: area],
        projectsByID: [project.id: project]
      ),
      now: Self.now
    )
    #expect(!visible)
  }

  @Test("an Active project under an Active area is visible") func fullyActiveChainVisible() {
    let area = Area(title: "active area", status: .active)
    let project = Project(title: "active project", status: .active, parent: .area(area.id))
    let action = Action(
      title: "deep",
      status: .toDo,
      parent: .project(project.id),
      createdAt: Self.now
    )

    let visible = EngageVisibility.isVisible(
      for: UrgencyContext(
        action: action,
        areasByID: [area.id: area],
        projectsByID: [project.id: project]
      ),
      now: Self.now
    )
    #expect(visible)
  }
}
