// NotificationRescheduling.swift
//
// DO-24: the reactive glue between the local store and `NotificationScheduling`'s
// pure planner — the piece `NotificationScheduling.swift`'s module doc doesn't
// own, since it depends on `DatabaseClient`'s `@FetchAll` and this app's
// concrete `@AppStorage` preference keys (`Settings.swift`'s
// `NotificationTogglesSection`), neither of which that leaf module should
// know about.
//
// **Two independent triggers, one `reschedule()`.** A notification's
// schedule-worthiness depends on two things that change through two entirely
// different mechanisms: the action data itself (an `@FetchAll`-observed
// SQLite table, changed by local writes or a sync pull) and the per-kind
// toggle preferences (`@AppStorage`/`UserDefaults`, changed only by a Settings
// edit on *this* device). Both funnel into the same `reschedule()` pass — see
// ``NotificationReschedulerModel/observeActionRecordChanges()`` and
// ``NotificationReschedulerModel/observePreferenceChanges()`` for how each
// re-arms itself after firing once, and why that shape (not a poll loop) is
// used for both.
//
// **Why this can't lean on `ListModel`'s boundary-tick wake-up.** That
// mechanism (`ListFeature.swift`) exists to invalidate a view when *pure wall-
// clock time* crosses a threshold with no data change at all — nothing else
// would otherwise prompt a re-render. This module has the opposite shape: the
// OS itself wakes at the right instant to *fire* a scheduled notification
// (that's what `UNTimeIntervalNotificationTrigger` is for), so no in-process
// timer is needed for delivery. What DOES need the same "recompute fresh, diff
// against what's live, no-op when nothing changed" discipline is reacting to a
// *data* change — which is what ``reschedule()`` (via
// ``NotificationScheduling/NotificationPlanner/reconcile(desired:pendingIdentifiers:)``)
// does, and what the two `observe...` methods below exist to trigger it from.

import DatabaseClient
import Dependencies
import Foundation
import NotificationScheduling
import SQLiteData
import SharedModels

// MARK: - Preference storage keys

/// The three DO-21 `@AppStorage` keys `Settings.swift`'s
/// `NotificationTogglesSection` binds to, named once here so that view and
/// ``NotificationTogglePreferences/current`` below can never drift onto two
/// different literal strings for the "same" toggle.
enum NotificationPreferenceStorageKey {
  static let due = "com.junebash.WhatDo.notifications.due"
  static let planned = "com.junebash.WhatDo.notifications.planned"
  static let deferDate = "com.junebash.WhatDo.notifications.defer"
}

/// The `swift-dependencies` seam for the `UserDefaults` store
/// ``NotificationTogglePreferences/current`` reads. Registered rather than
/// reading `UserDefaults.standard` inline for the same reason
/// `NotificationClient` is injected rather than calling
/// `UNUserNotificationCenter.current()` inline: `.standard` is real,
/// process-wide, persistent state, so a test reading it directly is not
/// hermetic — it can observe whatever a previous run (or the real app, on a
/// dev machine) happened to leave behind. `liveValue` is still `.standard`,
/// the exact store `@AppStorage` itself reads/writes (this is a store
/// substitution for tests, not a second source of truth for the live app);
/// `testValue` is a fresh, uniquely-named suite so each test starts from
/// "nothing set" regardless of what any other test or process has stored.
private enum NotificationPreferencesDefaultsKey: DependencyKey {
  static var liveValue: SendableUserDefaults { SendableUserDefaults(store: .standard) }
  static var testValue: SendableUserDefaults {
    let suite =
      UserDefaults(suiteName: "com.junebash.WhatDo.tests.\(UUID().uuidString)") ?? .standard
    return SendableUserDefaults(store: suite)
  }
}

/// A `Sendable` box around `UserDefaults` — Foundation deliberately leaves it
/// non-`Sendable` (`@_nonSendable(_assumed)`), but the class is documented as
/// thread-safe for exactly the read/write calls this module makes, so a bare
/// `@unchecked Sendable` box (rather than actor-isolating a system type this
/// module doesn't own) is the right amount of ceremony here.
struct SendableUserDefaults: @unchecked Sendable { let store: UserDefaults }

extension DependencyValues {
  var notificationPreferencesDefaults: UserDefaults {
    get { self[NotificationPreferencesDefaultsKey.self].store }
    set { self[NotificationPreferencesDefaultsKey.self] = SendableUserDefaults(store: newValue) }
  }
}

extension NotificationTogglePreferences {
  /// Reads the current toggle state from ``DependencyValues/notificationPreferencesDefaults``
  /// (`.standard` live, matching `@AppStorage`) — so a toggle flipped in
  /// `SettingsView` is visible here the moment the write lands, with no
  /// SwiftUI environment plumbing required to reach a non-View reactive model
  /// (see this file's header for why a `UserDefaults`-level read, not a View-
  /// supplied value, is what ``NotificationReschedulerModel`` needs). Missing
  /// keys default to `true`, matching each `@AppStorage` toggle's own
  /// `wrappedValue: true` default.
  static var current: NotificationTogglePreferences {
    @Dependency(\.notificationPreferencesDefaults) var defaults
    return NotificationTogglePreferences(
      dueEnabled: defaults.object(forKey: NotificationPreferenceStorageKey.due) as? Bool ?? true,
      plannedEnabled: defaults.object(forKey: NotificationPreferenceStorageKey.planned) as? Bool
        ?? true,
      deferEnabled: defaults.object(forKey: NotificationPreferenceStorageKey.deferDate) as? Bool
        ?? true
    )
  }
}

// MARK: - Model

/// Owns the one reactive loop that keeps the system's pending local
/// notifications in sync with live action data and the user's per-kind
/// toggles. `AppModel` composes exactly one instance (mirroring
/// ``GlobalHotKeyCenter``'s "own exactly one live registration" shape) and
/// calls ``start()`` once, from each platform shell — see that method's doc.
@MainActor @Observable public final class NotificationReschedulerModel {
  /// Live (non-tombstoned) actions, observed reactively — the same
  /// `ActionRecord.live` query `ListModel`/`InboxModel` already fetch. This
  /// model keeps its own copy rather than reading `AppModel.list.actionRecords`
  /// so it stays constructible and independently testable without an
  /// `AppModel` in the loop, matching every other composed model in this file
  /// (``SettingsModel``, ``TagManagementModel``, ...).
  @ObservationIgnored @FetchAll(ActionRecord.live) public var actionRecords: [ActionRecord]

  @ObservationIgnored @Dependency(\.notificationClient) private var notificationClient
  @ObservationIgnored @Dependency(\.date) private var date

  /// The local wall-clock calendar ``NotificationScheduling/NotificationPlanner/plan(actions:preferences:now:calendar:)``
  /// canonicalizes fire instants against — notifications should fire at
  /// 9am *the user's* time, not some UTC-normalized hour, so this is the
  /// ordinary `\.calendar` dependency (`.autoupdatingCurrent` live), not
  /// ``UrgencyEngine``'s UTC one.
  @ObservationIgnored @Dependency(\.calendar) private var calendar

  /// Guards ``start()`` so a defensive re-call (there is currently exactly
  /// one call site per app shell, but nothing stops a future refactor from
  /// adding a second) never registers a duplicate change observer.
  @ObservationIgnored private var isStarted = false

  /// Guards ``reschedule()`` against two passes running concurrently — see
  /// that method's doc for why an unserialized pass can leave a stale or
  /// dropped notification behind.
  @ObservationIgnored private var isRescheduling = false

  /// Set whenever a ``reschedule()`` call arrives while another is already
  /// in flight; the in-flight pass checks this on its way out and, if set,
  /// loops for one more pass against fresh state instead of returning — see
  /// ``reschedule()``.
  @ObservationIgnored private var rescheduleRequested = false

  /// The toggle-preference snapshot as of the last time this model actually
  /// rescheduled because of one — see ``observePreferenceChanges()`` for why
  /// this exists (scoping a coarse, unfiltered `UserDefaults` notification
  /// down to "did one of the three keys we care about actually change").
  @ObservationIgnored private var lastKnownPreferences: NotificationTogglePreferences?

  public init() {}

  /// Force ``actionRecords`` to load synchronously — tests / warm-up, mirrors
  /// every other model's `load()` in this module.
  public func load() async throws { try await $actionRecords.load() }

  /// Begin owning DO-24's notification lifecycle for the rest of the process:
  /// load the current action set, request authorization once (non-blocking —
  /// see ``NotificationScheduling/NotificationClient/requestAuthorization``'s
  /// doc for why this call is safe to make unconditionally), run one
  /// reconcile pass against whatever's already pending from a prior launch,
  /// then arm both reactive triggers. Idempotent: a second call is a no-op.
  ///
  /// Called once from each platform shell's `WhatDoApp.init()`
  /// (`App/Sources/WhatDoApp.swift` / `App/iOS/Sources/WhatDoApp.swift`) —
  /// there only, not from `AppModel.init()` itself, for the identical
  /// testability reason ``AppModel/startGlobalHotKey()`` documents: tests that
  /// construct an `AppModel` against the test dependency stack must never
  /// touch a live system API by construction alone. `AppFeatureTests`
  /// constructs `AppModel` freely without ever calling this.
  public func start() {
    guard !isStarted else { return }
    isStarted = true
    // Seeded before the first reschedule pass so ``observePreferenceChanges()``'s
    // very first firing compares against "what we started with," not `nil`
    // (which would force a redundant reschedule on the first unrelated
    // defaults write of the process).
    lastKnownPreferences = .current
    Task { [weak self] in
      guard let self else { return }
      try? await self.load()
      await self.notificationClient.requestAuthorization()
      await self.reschedule()
    }
    observeActionRecordChanges()
    observePreferenceChanges()
  }

  /// Recompute the desired notification set from ``actionRecords`` + the
  /// current toggle preferences, and reconcile it against whatever the system
  /// already has pending. Safe to call redundantly — a no-op reconcile costs
  /// one system query and two empty-set no-ops.
  ///
  /// **Serialized and coalesced, not merely idempotent.** This has three
  /// `await` points (``NotificationScheduling/NotificationClient/pendingIdentifiers()``,
  /// ``NotificationScheduling/NotificationClient/cancel(_:)``,
  /// ``NotificationScheduling/NotificationClient/schedule(_:)``), and is
  /// called from two independent triggers
  /// (``observeActionRecordChanges()``, ``observePreferenceChanges()``) that
  /// can both fire in quick succession. Two concurrent passes computed
  /// against different snapshots racing at those await points would let
  /// whichever finishes last silently win — re-adding a notification the
  /// other pass had just cancelled, or vice versa. `isRescheduling` makes a
  /// call arriving mid-flight a cheap no-op that just flags
  /// `rescheduleRequested`; the in-flight pass checks that flag on its way
  /// out and loops for one more pass — against state read fresh at that
  /// point, never the snapshot it started with — instead of returning. So a
  /// change arriving mid-flight is guaranteed a pass that sees it, and at
  /// most one pass is ever actually talking to the system at a time.
  public func reschedule() async {
    guard !isRescheduling else {
      rescheduleRequested = true
      return
    }
    isRescheduling = true
    defer { isRescheduling = false }
    repeat {
      rescheduleRequested = false
      let desired = NotificationPlanner.plan(
        actions: actionRecords.map(\.action),
        preferences: .current,
        now: date.now,
        calendar: calendar
      )
      let pending = await notificationClient.pendingIdentifiers()
      let (toSchedule, toCancel) = NotificationPlanner.reconcile(
        desired: desired,
        pendingIdentifiers: pending
      )
      if !toCancel.isEmpty { await notificationClient.cancel(toCancel) }
      if !toSchedule.isEmpty { await notificationClient.schedule(toSchedule) }
    } while rescheduleRequested
  }

  /// Self-rearming observation of ``actionRecords``: reads it inside
  /// `withObservationTracking` (the same primitive a SwiftUI `body` uses under
  /// the hood to register a dependency), and on the next change hops back to
  /// the main actor, re-registers for the *next* change, and only then
  /// reschedules — the data-change analogue of
  /// ``ListFeature/ListModel/rearmBoundaryTick(after:)``'s self-rearming
  /// shape, applied to a *data* trigger instead of a *time* one (see the file
  /// header for why the two can't share one mechanism). `@FetchAll`'s own
  /// reactive plumbing is what actually fires this: an `ActionRecord`
  /// insert/update/delete in the underlying SQLite store invalidates
  /// ``actionRecords`` the same way a local write already invalidates
  /// `ListModel.engageActions`.
  ///
  /// **Re-arm before rescheduling, not after.** `withObservationTracking`'s
  /// `onChange` fires at most once per registration, so the window between a
  /// change firing and this re-registering is the one moment a *second*
  /// write would go unobserved. Re-arming first (this method itself does no
  /// awaiting — only the subsequent ``reschedule()`` call does) closes that
  /// window: a write landing during the `await reschedule()` below is caught
  /// by the fresh registration and still ends up in the coalesced
  /// ``reschedule()`` doc's "trailing pass," rather than being silently
  /// missed until some unrelated future change happens to fire this again.
  private func observeActionRecordChanges() {
    withObservationTracking {
      _ = actionRecords
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.observeActionRecordChanges()
        await self.reschedule()
      }
    }
  }

  /// The toggle-preference analogue of ``observeActionRecordChanges()``.
  /// `@AppStorage`/`UserDefaults` writes are not Observation-tracked (they
  /// predate `@Observable` and live entirely outside it), so this listens to
  /// `UserDefaults.didChangeNotification` instead — coarser than a per-key
  /// subscription (it fires on ANY default changing in the process, not only
  /// the three DO-24 keys: macOS window-frame autosave, `@SceneStorage`,
  /// unrelated `@AppStorage`, and state restoration all funnel through the
  /// same notification). Rather than let every one of those unrelated writes
  /// spawn its own ``reschedule()`` pass — an async
  /// `UNUserNotificationCenter` IPC round-trip apiece — this compares a
  /// snapshot of the three actual toggle values (``lastKnownPreferences``)
  /// against `.current` and only reschedules (updating the snapshot) when one
  /// has genuinely changed, collapsing the common case to one cheap
  /// `Equatable` check. One observer for the model's lifetime; not removed,
  /// since exactly one instance lives for the process's duration (mirroring
  /// ``start()``'s single-call contract).
  private func observePreferenceChanges() {
    NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        let current = NotificationTogglePreferences.current
        guard current != self.lastKnownPreferences else { return }
        self.lastKnownPreferences = current
        await self.reschedule()
      }
    }
  }
}
