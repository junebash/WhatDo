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
  .dependencies { try $0.bootstrapDatabase() }) struct NotificationReschedulingTests
{
  // The time limit bounds this test's deliberate hang-on-failure design (see
  // the loop comment below): event delivery here rides the main actor, which
  // the full parallel suite saturates — observed ~3 min under full-suite load
  // vs 0.06 s in isolation — so the limit must be generous, but without one a
  // regression wedges the whole runner instead of failing this one test.
  @Test(
    "start() runs an initial reschedule pass, and a live ActionRecord change triggers a second one",
    .timeLimit(.minutes(10))) func reschedulesOnActionRecordChange() async throws
  {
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
        }, schedule: { notifications in scheduledBatches.withValue { $0.append(notifications) } },
        cancel: { _ in })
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
          title: "Reactively scheduled", status: .toDo,
          dueDate: Date(timeIntervalSince1970: 1_000_000 + 3_600),
          createdAt: Date(timeIntervalSince1970: 1_000_000)))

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
}

/// Write an action straight into the client store, mirroring
/// `ActionFieldsModelTests.swift`'s own private `insert(_:)` — Swift's
/// file-scoped `private` makes that copy unreachable from here, so this is
/// this file's own copy of the same pattern, not a second design.
@MainActor private func insert(_ action: Action) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
}
