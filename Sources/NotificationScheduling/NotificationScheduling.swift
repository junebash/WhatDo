// NotificationScheduling
//
// DO-24: local notifications when an action's due/planned/defer date arrives,
// independently toggleable per kind, rescheduled whenever the underlying data
// changes. This module is split in two, deliberately, along the same seam
// `ApiClient` draws between `SharedAPI.syncRouter` (pure) and `URLSession`
// (thin, unmocked system I/O):
//
// - ``NotificationPlanner`` — everything the app's dates decide, as pure
//   functions of `[Action]` + preferences + `now` (plus, for reconciliation,
//   whatever the system already has pending). No `import UserNotifications`,
//   no async, no dependency injection. This is the file worth testing
//   exhaustively (`NotificationSchedulingTests`), because it is where every
//   real bug in "what should be scheduled" would actually live: a stale
//   notification surviving a completed action, a toggle silently not
//   honored, a past date firing on next launch.
// - ``NotificationClient`` (`NotificationClient.swift`) — the thin
//   `UNUserNotificationCenter` wrapper the planner's output is applied
//   through. Per this repo's "no seams for thin wrappers" rule, that file is
//   NOT elaborately mocked; its `testValue` fails loudly (`unimplemented`,
//   mirroring `ApiClient`'s own `testValue`) so a test that accidentally
//   exercises it fails fast rather than silently talking to a fake OS. Every
//   test in this module instead calls straight into ``NotificationPlanner``.
//
// **Why identifiers, not diffing, de-duplicate.** Every planned notification
// carries a deterministic identifier (``NotificationPlanner/identifier(for:kind:)``,
// `actionID` + kind, never a UUID minted per call). `UNUserNotificationCenter.add`
// replaces any pending request that already carries the identifier being
// added, so re-scheduling the same action+kind with a new fire date is
// already an overwrite, not a duplicate — ``NotificationPlanner/reconcile(desired:pendingIdentifiers:)``
// never needs to compare a candidate's *contents* against what's already
// pending, only decide what no longer belongs (see that function's doc for
// why "always re-push everything desired" is correct, not wasteful, here).

import Foundation
import SharedModels
import SharedUtilities

/// Which of an ``SharedModels/Action``'s three optional dates a notification
/// is anchored to. Named after the ``SharedModels/Action`` field it reads
/// (`deferDate`, not the bare `defer` keyword) so every reference stays a
/// plain identifier — no case needs backtick-escaping.
public enum ActionDateKind: String, CaseIterable, Sendable, Equatable, Hashable {
  case due
  case planned
  case deferDate

  /// The ``SharedModels/Action`` field this kind reads.
  var date: (Action) -> Date? {
    switch self {
    case .due: return \.dueDate
    case .planned: return \.plannedDate
    case .deferDate: return \.deferDate
    }
  }

  /// The notification body copy for this kind. `deferDate`'s wording is
  /// deliberately narrower than "now available": DO-41/42's real availability
  /// predicate also depends on blocking links and ancestor Area/Project
  /// status, none of which this module (or the OS, at fire time) recomputes —
  /// claiming the action is *available* would be wrong whenever a defer date
  /// passes on a still-blocked or still-on-hold action. This only ever
  /// asserts the one fact this module actually knows: the date itself was
  /// reached.
  var bodyText: String {
    switch self {
    case .due: return "Due now"
    case .planned: return "Planned for today"
    case .deferDate: return "Defer date reached"
    }
  }
}

/// The per-kind on/off state driving ``NotificationPlanner/plan(actions:preferences:now:)``
/// — the domain projection of `AppFeature/Settings.swift`'s three
/// `@AppStorage` toggles, kept a plain data type here so this module carries
/// no `AppStorage`/`UserDefaults` knowledge of its own (that read lives in
/// `AppFeature`, the one place that also owns the storage keys).
public struct NotificationTogglePreferences: Equatable, Sendable {
  public var dueEnabled: Bool
  public var plannedEnabled: Bool
  public var deferEnabled: Bool

  public init(dueEnabled: Bool, plannedEnabled: Bool, deferEnabled: Bool) {
    self.dueEnabled = dueEnabled
    self.plannedEnabled = plannedEnabled
    self.deferEnabled = deferEnabled
  }

  /// Whether `kind` is currently toggled on.
  func isEnabled(_ kind: ActionDateKind) -> Bool {
    switch kind {
    case .due: return dueEnabled
    case .planned: return plannedEnabled
    case .deferDate: return deferEnabled
    }
  }
}

/// One notification this app wants pending in the system, resolved from a
/// single action's single date. Carries everything ``NotificationClient/schedule``
/// needs to build a `UNNotificationRequest` without that thin layer having to
/// know anything about `Action`/`ActionDateKind` itself.
public struct PlannedNotification: Equatable, Sendable, Identifiable {
  public var id: String { identifier }

  /// Deterministic — see ``NotificationPlanner/identifier(for:kind:)``.
  public let identifier: String
  public let actionID: EntityID<Action>
  public let kind: ActionDateKind
  public let fireDate: Date
  public let title: String
  public let body: String
}

/// The pure decision core: what should be pending, and what that implies for
/// what's already pending. No system dependency, no async — every case here
/// is exercised directly by ``NotificationSchedulingTests`` with plain values.
public enum NotificationPlanner {
  /// Every identifier this module ever mints starts with this — the prefix
  /// ``NotificationClient``'s live implementation filters
  /// `getPendingNotificationRequests()` by, so a stray non-WhatDo local
  /// notification (there are none today, but nothing prevents one later)
  /// can never be swept up by ``reconcile(desired:pendingIdentifiers:)``.
  public static let identifierPrefix = "com.junebash.WhatDo.notification."

  /// The stable identifier for `actionID`'s `kind` notification. Deterministic
  /// in both id and kind (never includes the fire date or a random
  /// component) so scheduling the same action+kind twice — the normal case
  /// every time ``plan(actions:preferences:now:)`` re-runs after an
  /// unrelated edit — targets the exact same pending request instead of
  /// minting a duplicate.
  public static func identifier(for actionID: EntityID<Action>, kind: ActionDateKind) -> String {
    "\(identifierPrefix)\(kind.rawValue).\(actionID.rawValue.uuidString)"
  }

  /// The fixed local hour (9am) every notification fires at — see
  /// ``canonicalFireDate(for:calendar:)`` for why a fixed morning hour, not
  /// the stored date's own incidental time-of-day, is what actually gets
  /// scheduled.
  public static let morningReminderHour = 9

  /// The full set of notifications that should be pending right now, given
  /// `actions`, the user's per-kind toggles, and the current time.
  ///
  /// A candidate is included only when its canonical fire instant (see
  /// ``canonicalFireDate(for:calendar:)``) is strictly in the future
  /// (`> now`): a boundary that has already passed already "arrived" by the
  /// time this runs (e.g. the app was offline or closed when it crossed), so
  /// scheduling it now would fire a notification for an event the user may
  /// have already seen and acted on, the DO-24 analogue of the boundary-tick
  /// module's "never re-announce a boundary already crossed" discipline.
  /// Terminal actions (``SharedModels/ActionStatusCategory/isTerminal``) are
  /// excluded outright — a completed or cancelled action has nothing left to
  /// remind about, and letting one linger here would be exactly the kind of
  /// stale notification DO-24 asks to be cleaned up, not merely tolerated
  /// until reconciled away.
  public static func plan(
    actions: [Action],
    preferences: NotificationTogglePreferences,
    now: Date,
    calendar: Calendar
  ) -> [PlannedNotification] {
    actions.flatMap { action -> [PlannedNotification] in
      guard !action.status.isTerminal else { return [] }
      return ActionDateKind.allCases.compactMap { kind -> PlannedNotification? in
        guard preferences.isEnabled(kind), let date = kind.date(action) else { return nil }
        let fireDate = canonicalFireDate(for: date, calendar: calendar)
        guard fireDate > now else { return nil }
        return PlannedNotification(
          identifier: identifier(for: action.id, kind: kind),
          actionID: action.id,
          kind: kind,
          fireDate: fireDate,
          title: action.title,
          body: kind.bodyText
        )
      }
    }
  }

  /// Canonicalizes `date` — a calendar-day value that, per the module's date
  /// pickers, may carry an arbitrary, user-invisible time-of-day (whatever
  /// instant `.now` happened to be when the user first turned the row on) —
  /// to a deterministic fire instant: ``morningReminderHour`` local time on
  /// that same calendar day. Every other consumer of these dates (ViewSpec,
  /// UrgencyEngine) already treats them as calendar days and normalizes with
  /// `startOfDay`; this is that same normalization, plus a fixed morning hour
  /// so the notification fires at a sensible time rather than local
  /// midnight. Two dates landing on the same calendar day always canonicalize
  /// to the identical instant, regardless of what incidental time-of-day
  /// either was captured at — the bug this fixes.
  ///
  /// `calendar.date(byAdding:to:)` is optional only for calendar arithmetic
  /// that overflows a representable date; adding whole hours to a valid
  /// `startOfDay` never does, but the day's own start is used as a safe
  /// (never nil-swallowing-into-silence) fallback rather than force-unwrapping.
  private static func canonicalFireDate(for date: Date, calendar: Calendar) -> Date {
    let dayStart = calendar.startOfDay(for: date)
    return calendar.date(byAdding: .hour, value: morningReminderHour, to: dayStart) ?? dayStart
  }

  /// What to actually do to reconcile `pendingIdentifiers` (everything the
  /// system currently holds pending, already filtered to WhatDo's own
  /// ``identifierPrefix``) with `desired` (this call's fresh
  /// ``plan(actions:preferences:now:)`` output).
  ///
  /// `toSchedule` is always every entry in `desired`, never a filtered
  /// subset. That is intentional, not a missed optimization: because
  /// identifiers are deterministic (see ``identifier(for:kind:)``) and
  /// `UNUserNotificationCenter.add` replaces a pending request sharing its
  /// identifier, re-submitting an already-current request is a harmless
  /// overwrite — while computing "did this one actually change" would
  /// require decoding a system `UNNotificationRequest`'s trigger back into a
  /// `Date` for comparison, real complexity this module has no need for.
  /// `toCancel` is `pendingIdentifiers` minus `desired`'s identifiers: every
  /// pending WhatDo notification this fresh plan no longer wants —
  /// covering a date cleared, a toggle turned off, an action completed, or
  /// an action deleted (``SharedModels/Action`` deletions already drop out of
  /// `actions` before this is called, since callers source `actions` from a
  /// live/non-tombstoned query).
  public static func reconcile(
    desired: [PlannedNotification],
    pendingIdentifiers: Set<String>
  ) -> (toSchedule: [PlannedNotification], toCancel: Set<String>) {
    let desiredIdentifiers = Set(desired.map(\.identifier))
    return (toSchedule: desired, toCancel: pendingIdentifiers.subtracting(desiredIdentifiers))
  }
}
