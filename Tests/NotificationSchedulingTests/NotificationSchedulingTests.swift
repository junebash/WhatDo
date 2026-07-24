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
  /// A fixed UTC calendar, not `.current` / `.autoupdatingCurrent` — this
  /// suite asserts on the exact canonicalized fire instant
  /// ``NotificationPlanner/plan(actions:preferences:now:calendar:)`` produces
  /// (``NotificationPlanner/morningReminderHour`` on the stored date's
  /// calendar day), so the calendar itself must be deterministic regardless
  /// of the machine running the test.
  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  /// 8am — deliberately *before* ``NotificationPlanner/morningReminderHour``
  /// (9am) on its own calendar day, so a same-day due date (whatever
  /// incidental time-of-day it carries) canonicalizes to a fire instant that
  /// is still in this suite's future, and a due date on the *previous*
  /// calendar day canonicalizes to one already in the past.
  private static let now = Self.calendar.date(
    from: DateComponents(year: 2024, month: 3, day: 10, hour: 8, minute: 0)
  )!
  /// Same calendar day as ``now``, but late in the evening — the whole point
  /// being that this incidental time-of-day must NOT survive into the
  /// scheduled fire date; only the calendar day does.
  private static let future = Self.calendar.date(
    from: DateComponents(year: 2024, month: 3, day: 10, hour: 23, minute: 13)
  )!
  /// The previous calendar day — its ``NotificationPlanner/morningReminderHour``
  /// instant has already elapsed relative to ``now``, regardless of the raw
  /// time-of-day stored here.
  private static let past = Self.calendar.date(
    from: DateComponents(year: 2024, month: 3, day: 9, hour: 20, minute: 0)
  )!
  /// ``now``'s own calendar day, canonicalized — the fire instant every
  /// `future`-dated candidate in this suite is expected to resolve to.
  private static let canonicalFutureFireDate = Self.calendar.date(
    from: DateComponents(
      year: 2024,
      month: 3,
      day: 10,
      hour: NotificationPlanner.morningReminderHour,
      minute: 0
    )
  )!

  private static let allEnabled = NotificationTogglePreferences(
    dueEnabled: true,
    plannedEnabled: true,
    deferEnabled: true
  )

  private static func action(
    status: ActionStatusCategory = .toDo,
    dueDate: Date? = nil,
    deferDate: Date? = nil,
    plannedDate: Date? = nil
  ) -> Action {
    withDependencies {
      $0.uuid = .incrementing
    } operation: {
      Action(
        title: "Some action",
        status: status,
        dueDate: dueDate,
        deferDate: deferDate,
        plannedDate: plannedDate,
        createdAt: Self.now
      )
    }
  }

  // MARK: plan(actions:preferences:now:)

  @Test("schedules one notification per set future date, honoring every toggle")
  func schedulesEveryEnabledFutureDate() {
    let action = Self.action(dueDate: Self.future, deferDate: Self.future, plannedDate: Self.future)

    let planned = NotificationPlanner.plan(
      actions: [action],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )

    #expect(Set(planned.map(\.kind)) == Set(ActionDateKind.allCases))
    #expect(planned.allSatisfy { $0.actionID == action.id })
    // Canonicalized to `morningReminderHour` on `future`'s calendar day, NOT
    // the raw 23:13 `future` itself — the fix this test exists to guard.
    #expect(planned.allSatisfy { $0.fireDate == Self.canonicalFutureFireDate })
  }

  @Test(
    "two actions whose stored dates land on the same calendar day but carry different incidental times-of-day produce identical fire dates"
  ) func sameCalendarDayDifferentTimesProduceIdenticalFireDate() {
    // One picked in the early morning, one late at night — the exact DO-24
    // review scenario: two rows toggled on at different times of day, both
    // set to "the same day."
    let earlyPick = Self.calendar.date(
      from: DateComponents(year: 2024, month: 3, day: 12, hour: 6, minute: 5)
    )!
    let latePick = Self.calendar.date(
      from: DateComponents(year: 2024, month: 3, day: 12, hour: 23, minute: 47)
    )!
    let now = Self.calendar.date(
      from: DateComponents(year: 2024, month: 3, day: 12, hour: 0, minute: 0)
    )!

    // Minted inside one `.incrementing` scope for guaranteed-distinct ids —
    // see `identifiersAreDistinctPerActionAndKind` for why.
    let (early, late) = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      (
        Action(title: "Early toggle", status: .toDo, dueDate: earlyPick, createdAt: now),
        Action(title: "Late toggle", status: .toDo, dueDate: latePick, createdAt: now)
      )
    }

    let planned = NotificationPlanner.plan(
      actions: [early, late],
      preferences: Self.allEnabled,
      now: now,
      calendar: Self.calendar
    )

    #expect(planned.count == 2)
    #expect(Set(planned.map(\.fireDate)).count == 1)
  }

  @Test("a disabled toggle drops that kind, even with a live future date")
  func disabledToggleIsExcluded() {
    let action = Self.action(dueDate: Self.future, deferDate: Self.future, plannedDate: Self.future)
    let preferences = NotificationTogglePreferences(
      dueEnabled: false,
      plannedEnabled: true,
      deferEnabled: true
    )

    let planned = NotificationPlanner.plan(
      actions: [action],
      preferences: preferences,
      now: Self.now,
      calendar: Self.calendar
    )

    #expect(!planned.contains { $0.kind == .due })
    #expect(planned.contains { $0.kind == .planned })
    #expect(planned.contains { $0.kind == .deferDate })
  }

  @Test("a date whose canonicalized fire instant has already passed is never scheduled")
  func pastDateExcluded() {
    let action = Self.action(dueDate: Self.past)

    let planned = NotificationPlanner.plan(
      actions: [action],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )

    #expect(planned.isEmpty)
  }

  @Test(
    "a due date whose canonicalized fire instant exactly equals `now` is not scheduled — only strictly future instants are"
  ) func exactlyNowExcluded() {
    // `Self.now` (8am) canonicalizes to the same `canonicalFutureFireDate`
    // (9am) `Self.future` (23:13, same calendar day) does — the point being
    // that the raw stored time-of-day is irrelevant, only the calendar day
    // and the fixed reminder hour are.
    let action = Self.action(dueDate: Self.now)

    let planned = NotificationPlanner.plan(
      actions: [action],
      preferences: Self.allEnabled,
      now: Self.canonicalFutureFireDate,
      calendar: Self.calendar
    )

    #expect(planned.isEmpty)
  }

  @Test("terminal actions are excluded regardless of otherwise-live future dates")
  func terminalActionsExcluded() {
    let done = Self.action(status: .done, dueDate: Self.future)
    let cancelled = Self.action(status: .cancelled, dueDate: Self.future)

    let planned = NotificationPlanner.plan(
      actions: [done, cancelled],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )

    #expect(planned.isEmpty)
  }

  @Test("an action with no dates set produces nothing") func noDatesProducesNothing() {
    let action = Self.action()

    let planned = NotificationPlanner.plan(
      actions: [action],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )

    #expect(planned.isEmpty)
  }

  @Test("identifiers are deterministic across repeated planning calls")
  func identifiersAreDeterministic() {
    let action = Self.action(dueDate: Self.future)

    let first = NotificationPlanner.plan(
      actions: [action],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )
    let second = NotificationPlanner.plan(
      actions: [action],
      preferences: Self.allEnabled,
      now: Self.now.addingTimeInterval(60),
      calendar: Self.calendar
    )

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
          title: "First",
          status: .toDo,
          dueDate: Self.future,
          plannedDate: Self.future,
          createdAt: Self.now
        ), Action(title: "Second", status: .toDo, dueDate: Self.future, createdAt: Self.now)
      )
    }

    let planned = NotificationPlanner.plan(
      actions: [first, second],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )

    #expect(Set(planned.map(\.identifier)).count == planned.count)
  }

  // MARK: reconcile(desired:pendingIdentifiers:)

  @Test("reconcile always re-pushes every desired notification")
  func reconcileAlwaysSchedulesDesired() {
    let action = Self.action(dueDate: Self.future)
    let desired = NotificationPlanner.plan(
      actions: [action],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )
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
      actions: [completed],
      preferences: Self.allEnabled,
      now: Self.now,
      calendar: Self.calendar
    )

    let result = NotificationPlanner.reconcile(
      desired: desired,
      pendingIdentifiers: previouslyPending
    )

    #expect(result.toSchedule.isEmpty)
    #expect(result.toCancel == [liveIdentifier])
  }
}
