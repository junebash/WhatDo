// DO-24: exhaustive coverage of `NotificationPlanner`, the pure decision core
// `NotificationScheduling.swift`'s module doc describes as "where every real
// bug in 'what should be scheduled' would actually live." Nothing here
// touches `NotificationClient` — see that file's header for why it has no
// mock to test against instead.

import Dependencies
import Foundation
import Testing

@testable import NotificationScheduling
@testable import SharedModels
@testable import SharedUtilities

@Suite("NotificationScheduling") struct NotificationSchedulingTests {
  private static let now = Date(timeIntervalSince1970: 1_700_000_000)
  private static let future = now.addingTimeInterval(3_600)
  private static let past = now.addingTimeInterval(-3_600)

  private static let allEnabled = NotificationTogglePreferences(
    dueEnabled: true, plannedEnabled: true, deferEnabled: true)

  private static func action(
    status: ActionStatusCategory = .toDo, dueDate: Date? = nil, deferDate: Date? = nil,
    plannedDate: Date? = nil
  ) -> Action {
    withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Action(
        title: "Some action", status: status, dueDate: dueDate, deferDate: deferDate,
        plannedDate: plannedDate, createdAt: Self.now)
    }
  }

  // MARK: plan(actions:preferences:now:)

  @Test("schedules one notification per set future date, honoring every toggle")
  func schedulesEveryEnabledFutureDate() {
    let action = Self.action(dueDate: Self.future, deferDate: Self.future, plannedDate: Self.future)

    let planned = NotificationPlanner.plan(
      actions: [action], preferences: Self.allEnabled, now: Self.now)

    #expect(Set(planned.map(\.kind)) == Set(ActionDateKind.allCases))
    #expect(planned.allSatisfy { $0.actionID == action.id })
    #expect(planned.allSatisfy { $0.fireDate == Self.future })
  }

  @Test("a disabled toggle drops that kind, even with a live future date")
  func disabledToggleIsExcluded() {
    let action = Self.action(dueDate: Self.future, deferDate: Self.future, plannedDate: Self.future)
    let preferences = NotificationTogglePreferences(
      dueEnabled: false, plannedEnabled: true, deferEnabled: true)

    let planned = NotificationPlanner.plan(
      actions: [action], preferences: preferences, now: Self.now)

    #expect(!planned.contains { $0.kind == .due })
    #expect(planned.contains { $0.kind == .planned })
    #expect(planned.contains { $0.kind == .deferDate })
  }

  @Test("a date that has already passed is never scheduled") func pastDateExcluded() {
    let action = Self.action(dueDate: Self.past)

    let planned = NotificationPlanner.plan(
      actions: [action], preferences: Self.allEnabled, now: Self.now)

    #expect(planned.isEmpty)
  }

  @Test("a date exactly at `now` is not scheduled — only strictly future dates are")
  func exactlyNowExcluded() {
    let action = Self.action(dueDate: Self.now)

    let planned = NotificationPlanner.plan(
      actions: [action], preferences: Self.allEnabled, now: Self.now)

    #expect(planned.isEmpty)
  }

  @Test("terminal actions are excluded regardless of otherwise-live future dates")
  func terminalActionsExcluded() {
    let done = Self.action(status: .done, dueDate: Self.future)
    let cancelled = Self.action(status: .cancelled, dueDate: Self.future)

    let planned = NotificationPlanner.plan(
      actions: [done, cancelled], preferences: Self.allEnabled, now: Self.now)

    #expect(planned.isEmpty)
  }

  @Test("an action with no dates set produces nothing") func noDatesProducesNothing() {
    let action = Self.action()

    let planned = NotificationPlanner.plan(
      actions: [action], preferences: Self.allEnabled, now: Self.now)

    #expect(planned.isEmpty)
  }

  @Test("identifiers are deterministic across repeated planning calls")
  func identifiersAreDeterministic() {
    let action = Self.action(dueDate: Self.future)

    let first = NotificationPlanner.plan(
      actions: [action], preferences: Self.allEnabled, now: Self.now)
    let second = NotificationPlanner.plan(
      actions: [action], preferences: Self.allEnabled, now: Self.now.addingTimeInterval(60))

    #expect(first.map(\.identifier) == second.map(\.identifier))
  }

  @Test("identifiers are distinct per action and per kind")
  func identifiersAreDistinctPerActionAndKind() {
    // Both actions are minted inside one `.incrementing` scope so they get
    // sequential, guaranteed-distinct ids — two independent calls to
    // `Self.action(...)` would each start a fresh incrementing generator at
    // its zero value and collide.
    let (first, second) = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      (
        Action(
          title: "First", status: .toDo, dueDate: Self.future, plannedDate: Self.future,
          createdAt: Self.now),
        Action(title: "Second", status: .toDo, dueDate: Self.future, createdAt: Self.now)
      )
    }

    let planned = NotificationPlanner.plan(
      actions: [first, second], preferences: Self.allEnabled, now: Self.now)

    #expect(Set(planned.map(\.identifier)).count == planned.count)
  }

  // MARK: reconcile(desired:pendingIdentifiers:)

  @Test("reconcile always re-pushes every desired notification")
  func reconcileAlwaysSchedulesDesired() {
    let action = Self.action(dueDate: Self.future)
    let desired = NotificationPlanner.plan(
      actions: [action], preferences: Self.allEnabled, now: Self.now)
    let alreadyPending = Set(desired.map(\.identifier))

    let result = NotificationPlanner.reconcile(desired: desired, pendingIdentifiers: alreadyPending)

    #expect(result.toSchedule.map(\.identifier) == desired.map(\.identifier))
    #expect(result.toCancel.isEmpty)
  }

  @Test("reconcile cancels a pending identifier no longer in the desired set")
  func reconcileCancelsStalePending() {
    let staleIdentifier = "com.junebash.WhatDo.notification.due.\(UUID().uuidString)"

    let result = NotificationPlanner.reconcile(desired: [], pendingIdentifiers: [staleIdentifier])

    #expect(result.toSchedule.isEmpty)
    #expect(result.toCancel == [staleIdentifier])
  }

  @Test("reconcile with nothing pending and nothing desired does nothing")
  func reconcileNoOpWhenBothEmpty() {
    let result = NotificationPlanner.reconcile(desired: [], pendingIdentifiers: [])

    #expect(result.toSchedule.isEmpty)
    #expect(result.toCancel.isEmpty)
  }

  @Test("a completed action's prior notification is cancelled, not re-scheduled")
  func completingAnActionCancelsItsPendingNotification() {
    let action = Self.action(status: .toDo, dueDate: Self.future)
    let liveIdentifier = NotificationPlanner.identifier(for: action.id, kind: .due)

    // Simulate the prior pass, before the action completed.
    let previouslyPending: Set<String> = [liveIdentifier]

    // The action is now done (same id, mutated in place); a fresh plan sees
    // nothing to schedule for it.
    var completed = action
    completed.status = .done
    let desired = NotificationPlanner.plan(
      actions: [completed], preferences: Self.allEnabled, now: Self.now)

    let result = NotificationPlanner.reconcile(
      desired: desired, pendingIdentifiers: previouslyPending)

    #expect(result.toSchedule.isEmpty)
    #expect(result.toCancel == [liveIdentifier])
  }
}
