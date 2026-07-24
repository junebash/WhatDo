// DO-24: proves the one load-bearing assumption `NotificationScheduling`'s
// pure-logic tests can't touch — that
// ``AppFeature/NotificationReschedulerModel``'s `withObservationTracking`
// self-rearm (`NotificationRescheduling.swift`) actually fires when
// `@FetchAll(ActionRecord.live)` changes, the same way
// `ListFeature/ListModel`'s reactive re-render does. That mechanism is new
// here (`ListModel`'s own boundary-tick precedent only proves a *stored*
// `@Observable` property invalidates a tracked read, not that `@FetchAll`'s
// own — `@ObservationIgnored`, self-managed — observation flows through the
// same primitive), so it earns its own direct test rather than being taken on
// faith.
//
// Per this repo's "no seams for thin wrappers" rule, `NotificationClient`
// itself is never elaborately mocked (see that type's file header) — but the
// DI seam it already requires is exactly what lets a plain call-recording
// double stand in here, which is different from building a fake
// `UNUserNotificationCenter`: nothing below re-implements OS scheduling
// semantics, it only records that ``NotificationReschedulerModel/reschedule()``
// was invoked and with what pure-`NotificationScheduling`-layer inputs.

import DatabaseClient
import Dependencies
import DependenciesTestSupport
import Foundation
import NotificationScheduling
import SQLiteData
import SharedModels
import Testing

@testable import AppFeature

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependency(
    \.calendar,
    {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(identifier: "UTC")!
      return calendar
    }()
  ),
  .dependencies { try $0.bootstrapDatabase() }
) struct NotificationReschedulingTests {
  // The time limit bounds this test's deliberate hang-on-failure design (see
  // the loop comment below): event delivery here rides the main actor, which
  // the full parallel suite saturates — observed ~3 min under full-suite load
  // vs 0.06 s in isolation — so the limit must be generous, but without one a
  // regression wedges the whole runner instead of failing this one test.
  @Test(
    "start() runs an initial reschedule pass, and a live ActionRecord change triggers a second one",
    .timeLimit(.minutes(10))
  ) func reschedulesOnActionRecordChange() async throws {
    let (callStream, callContinuation) = AsyncStream<Void>.makeStream()
    let scheduledBatches = LockIsolated<[[PlannedNotification]]>([])

    try await withDependencies {
      $0.notificationClient = NotificationClient(
        requestAuthorization: {},
        // `reschedule()` calls `pendingIdentifiers()` on every pass —
        // recording each call (rather than `schedule`, which only fires when
        // there's something new to push) is what makes even a "nothing
        // changed" pass observable.
        pendingIdentifiers: {
          callContinuation.yield(())
          return []
        },
        // Also yields, strictly *after* recording the batch: `pendingIdentifiers`'s
        // yield alone isn't sufficient to prove a schedule happened — a
        // consumer already parked in `calls.next()` can resume the instant
        // `pendingIdentifiers` yields, which lands *before* this same pass's
        // `schedule(_:)` call (its own await point) ever runs, so polling
        // only on `pendingIdentifiers`'s signal can observe `scheduledBatches`
        // one step stale. Appending here happens-before this yield in the
        // same synchronous closure invocation, so any consumer resumed by
        // *this* event is guaranteed to see the fresh append.
        schedule: { notifications in
          scheduledBatches.withValue { $0.append(notifications) }
          callContinuation.yield(())
        },
        cancel: { _ in }
      )
    } operation: {
      let model = NotificationReschedulerModel()
      var calls = callStream.makeAsyncIterator()

      model.start()
      // The initial pass `start()` kicks off (load, then one reschedule) —
      // proves the stream itself is alive before anything else happens.
      await calls.next()

      // A brand-new live action with a future due date, written straight to
      // the client store (mirroring every other AppFeatureTests DB-seed
      // helper) — no SyncEngine round-trip needed, since `@FetchAll` observes
      // the table directly.
      try insert(
        Action(
          title: "Reactively scheduled",
          status: .toDo,
          // A full day out, not merely an hour: the planner now canonicalizes
          // to `morningReminderHour` on the due date's own calendar day (DO-24
          // review), so an hour-out due date landing before that hour on
          // `now`'s own day would canonicalize to an already-past instant and
          // never be scheduled at all — this only needs to prove the reactive
          // rearm fires, so a due date on a later calendar day sidesteps that
          // entirely.
          dueDate: Date(timeIntervalSince1970: 1_000_000 + 2 * 86_400),
          createdAt: Date(timeIntervalSince1970: 1_000_000)
        )
      )

      // GRDB's `ValueObservation` can deliver more than one settling
      // notification around a subscribe/load boundary, so more than one
      // `pendingIdentifiers()` call can land before the pass that actually
      // sees the freshly-inserted row — keep consuming real events (never a
      // fixed sleep) until one produces it. If the `withObservationTracking`
      // self-rearm never fires at all, this hangs until the test's own
      // timeout: a loud failure, not a false pass.
      var found = false
      for _ in 0..<20 {
        await calls.next()
        if scheduledBatches.value.last?.map(\.title) == ["Reactively scheduled"] {
          found = true
          break
        }
      }

      #expect(found)
    }
  }

  @Test(
    "a reschedule() call arriving while another is in flight coalesces into one trailing pass against fresh state, instead of racing its own pass"
  ) func concurrentRescheduleCoalescesIntoTrailingPass() async throws {
    let pendingIdentifiersCallCount = LockIsolated(0)
    let scheduledBatches = LockIsolated<[[PlannedNotification]]>([])
    // Yielded every time `pendingIdentifiers()` is entered — lets the test
    // know the in-flight pass has reached (and, on its first call, is
    // parked inside) that point, without any timing-dependent guessing.
    let (entered, enteredContinuation) = AsyncStream<Void>.makeStream()
    // Consumed by `pendingIdentifiers()`'s *first* call only, so the test can
    // hold that first pass in flight for as long as it needs to.
    let (gate, gateContinuation) = AsyncStream<Void>.makeStream()

    try await withDependencies {
      $0.notificationClient = NotificationClient(
        requestAuthorization: {},
        pendingIdentifiers: {
          let callIndex = pendingIdentifiersCallCount.withValue {
            $0 += 1
            return $0
          }
          enteredContinuation.yield(())
          if callIndex == 1 { for await _ in gate { break } }
          return []
        },
        schedule: { notifications in scheduledBatches.withValue { $0.append(notifications) } },
        cancel: { _ in }
      )
    } operation: {
      let model = NotificationReschedulerModel()
      try await model.load()
      var enteredCalls = entered.makeAsyncIterator()

      // The first pass: spawned, not awaited here — it parks inside its
      // first `pendingIdentifiers()` call until the gate opens, below.
      let firstPass = Task { await model.reschedule() }
      await enteredCalls.next()

      // A second call arrives while the first is still in flight (the
      // in-flight pass is provably still parked on `gate`, so `isRescheduling`
      // is provably still `true`): this must coalesce into a no-op flag set,
      // never launch its own concurrent pass against the system.
      await model.reschedule()

      // Written while the first pass is still parked, *after* it already
      // computed its (now-stale) `desired` set from the pre-insert empty
      // table — only a genuinely fresh second pass, not a re-push of the
      // first pass's stale snapshot, would ever see this.
      try insert(
        Action(
          title: "Seen only by the coalesced trailing pass",
          status: .toDo,
          dueDate: Date(timeIntervalSince1970: 1_000_000 + 2 * 86_400),
          createdAt: Date(timeIntervalSince1970: 1_000_000)
        )
      )

      gateContinuation.yield(())
      gateContinuation.finish()
      await firstPass.value

      // Exactly one trailing pass — not zero (the coalesced request was
      // dropped) and not a runaway repeat (a stale flag never clearing).
      #expect(pendingIdentifiersCallCount.value == 2)
      #expect(
        scheduledBatches.value.last?.map(\.title) == ["Seen only by the coalesced trailing pass"]
      )
    }
  }
}

/// Write an action straight into the client store, mirroring
/// `ActionFieldsModelTests.swift`'s own private `insert(_:)` — Swift's
/// file-scoped `private` makes that copy unreachable from here, so this is
/// this file's own copy of the same pattern, not a second design.
@MainActor private func insert(_ action: Action) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
}
