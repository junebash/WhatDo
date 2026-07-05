import Clocks
import Dependencies
import DependenciesTestSupport
import Foundation
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing

@testable import DatabaseClient
@testable import ListFeature

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  // A never-advanced clock parks the debounced auto-sync so tests that don't
  // exercise it aren't disturbed by it (the tests that do install their own).
  .dependency(\.continuousClock, TestClock()), .dependencies { try $0.bootstrapDatabase() })
struct ListFeatureTests {
  // MARK: Done-when acceptance

  @Test("adding tasks then tuning a coefficient reorders the engage list by urgency")
  func addAndReorderByCoefficient() async throws {
    let model = ListModel()

    // Add two tasks through the model's intents (optimistic writes via SyncEngine).
    model.newActionTitle = "Low priority"
    model.addAction()
    model.newActionTitle = "High priority"
    model.addAction()
    try await model.load()

    // Both are listed; the field was cleared.
    #expect(model.engageActions.map(\.title).sorted() == ["High priority", "Low priority"])
    #expect(model.newActionTitle.isEmpty)

    // Give them distinct priorities. Ages are equal (constant clock), so with the
    // default coefficients (high = 6 > low = 1) the high-priority task ranks first.
    let low = try #require(model.engageActions.first { $0.title == "Low priority" })
    let high = try #require(model.engageActions.first { $0.title == "High priority" })
    model.setPriority(.low, for: low)
    model.setPriority(.high, for: high)
    try await model.load()

    #expect(model.engageActions.map(\.title) == ["High priority", "Low priority"])

    // The user bumps the low-priority coefficient above high's — the order flips.
    model.setCoefficient(.low, to: 10)
    try await model.load()

    #expect(model.engageActions.map(\.title) == ["Low priority", "High priority"])
    #expect(model.coefficient(for: .low) == 10)
  }

  // MARK: Debounced auto-sync

  @Test("a local write eventually triggers an auto-sync once the debounce elapses")
  func writeTriggersAutoSync() async throws {
    let clock = TestClock()
    let syncs = LockIsolated(0)
    try await withDependencies {
      $0.continuousClock = clock
      // Count sync passes without needing a real transport; writes still enqueue.
      // Cancellation check: the debounce task must hand off before `syncNow`
      // cancels `pendingAutoSync`, or the sync itself runs cancelled and any
      // real network request inside it would fail immediately.
      $0.syncEngine.sync = {
        try Task.checkCancellation()
        syncs.withValue { $0 += 1 }
        return SyncOutcome()
      }
    } operation: {
      let model = ListModel()
      model.newActionTitle = "Task"
      model.addAction()

      // The write does not sync immediately — it waits out the debounce.
      await Task.yield()
      #expect(syncs.value == 0)

      // Capture the task before advancing: it clears `pendingAutoSync` as it
      // hands off to `syncNow`, so the property may be nil by the time it runs.
      let autoSync = model.pendingAutoSync
      await clock.advance(by: .seconds(2))
      await autoSync?.value
      #expect(syncs.value == 1)
    }
  }

  @Test("rapid successive writes coalesce into a single auto-sync") func rapidWritesCoalesce()
    async throws
  {
    let clock = TestClock()
    let syncs = LockIsolated(0)
    try await withDependencies {
      $0.continuousClock = clock
      $0.syncEngine.sync = {
        try Task.checkCancellation()
        syncs.withValue { $0 += 1 }
        return SyncOutcome()
      }
    } operation: {
      let model = ListModel()

      model.newActionTitle = "First"
      model.addAction()
      await Task.yield()
      // Partway through the first debounce, a second write reschedules it.
      await clock.advance(by: .seconds(1))
      model.newActionTitle = "Second"
      model.addAction()
      await Task.yield()

      // One more second: the first write's original deadline passes, but it was
      // cancelled, so nothing has synced yet.
      await clock.advance(by: .seconds(1))
      #expect(syncs.value == 0)

      // A full debounce after the last write, exactly one sync fires. Capture
      // the task first — it clears `pendingAutoSync` as it hands off.
      let autoSync = model.pendingAutoSync
      await clock.advance(by: .seconds(1))
      await autoSync?.value
      #expect(syncs.value == 1)
    }
  }

  @Test("completing an action drops it out of the engage list") func completeRemovesFromList()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient

    // Completing moves the action to Done, a non-Triage category that §8.4
    // requires to have a parent; a bare capture lands in Triage (parentless), so
    // seed a parented, actionable action to legally exercise completion.
    let action = Action(
      title: "Ephemeral", status: .toDo, parent: .area(ID<Area>(rawValue: UUID())))
    try databaseClient.enqueue(.create(action))

    let model = ListModel()
    try await model.load()
    #expect(model.engageActions.count == 1)

    let listed = try #require(model.engageActions.first)
    model.complete(listed)
    try await model.load()

    #expect(model.engageActions.isEmpty)
  }

  @Test("completing a bare Triage capture checks it off directly, no clarify needed (FU-01)")
  func completeTriageCaptureSucceeds() async throws {
    let model = ListModel()
    model.newActionTitle = "Buy milk"
    model.addAction()
    try await model.load()

    // A bare capture lands in Triage, parentless (§8.4). Per FU-01 the Complete
    // button on it now works: a Done transition is terminal, which §8.4 exempts
    // from the parent-required rule, so the capture is checked off directly from
    // the inbox without first assigning a parent (clarify).
    let captured = try #require(model.engageActions.first)
    #expect(captured.status == .triage)

    model.complete(captured)
    try await model.load()

    // The capture completed and dropped out of engage; nothing was rejected.
    #expect(model.engageActions.isEmpty)
    #expect(model.lastErrorMessage == nil)
  }

  @Test("deleting an action drops it out of the engage list") func deleteRemovesFromList()
    async throws
  {
    let model = ListModel()
    model.newActionTitle = "Doomed"
    model.addAction()
    try await model.load()
    #expect(model.engageActions.count == 1)

    let action = try #require(model.engageActions.first)
    model.delete(action)
    try await model.load()

    #expect(model.engageActions.isEmpty)
  }

  // MARK: Sync-summary banner

  @Test("a successful sync summary auto-dismisses after the banner interval")
  func successSummaryAutoDismisses() async throws {
    let clock = TestClock()
    try await withDependencies {
      $0.continuousClock = clock
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let model = ListModel()
      await model.syncNow()

      // The success summary shows immediately, then fades once the interval
      // elapses; the auto-dismiss rides the same injected clock.
      #expect(model.syncSummary == "Synced — 1 pushed, 0 pulled.")
      await clock.advance(by: .seconds(4))
      await model.pendingSummaryDismiss?.value
      #expect(model.syncSummary == nil)
    }
  }

  @Test("a rejection summary stays up until dismissed") func rejectionSummaryLingers() async throws
  {
    let clock = TestClock()
    try await withDependencies {
      $0.continuousClock = clock
      $0.syncEngine.sync = {
        SyncOutcome(rejections: [RejectedMutation(id: .generate(), reason: .unknownEntity)])
      }
    } operation: {
      let model = ListModel()
      await model.syncNow()

      #expect(model.syncSummary != nil)
      // No auto-dismiss task is armed for a rejection, so time passing leaves
      // the message in place; only an explicit dismiss clears it.
      #expect(model.pendingSummaryDismiss == nil)
      await clock.advance(by: .seconds(10))
      #expect(model.syncSummary != nil)

      model.dismissSyncSummary()
      #expect(model.syncSummary == nil)
    }
  }
}
