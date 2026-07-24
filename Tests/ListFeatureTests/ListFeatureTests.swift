import ApiClient
import Clocks
import Dependencies
import DependenciesTestSupport
import Foundation
import Observation
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing
import ViewSpec

@testable import DatabaseClient
@testable import ListFeature

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  // A never-advanced clock parks the debounced auto-sync so tests that don't
  // exercise it aren't disturbed by it (the tests that do install their own).
  .dependency(\.continuousClock, TestClock()),
  .dependencies { try $0.bootstrapDatabase() }
) struct ListFeatureTests {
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
    // seed a parented, actionable action to legally exercise completion. The
    // area itself must be a real, resolvable (Active) record — DO-42's
    // availability gate now checks an ancestor area's own status rather than
    // treating "reached an area" as automatically eligible (DO-112), so an
    // unresolvable ancestor id would gate the action out before completion
    // ever entered the picture.
    let area = Area(title: "Some area")
    try insert(area)
    let action = Action(title: "Ephemeral", status: .toDo, parent: .area(area.id))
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
    #expect(model.lastWriteErrorMessage == nil)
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

  @Test(
    "a rejection summary replacing a faded-not-yet success is still classified lingering — clearAutoDismissingSyncSummary leaves it alone"
  ) func rejectionAfterSuccessIsNotClassifiedAutoDismissing() async throws {
    let clock = TestClock()
    let syncCount = LockIsolated(0)
    try await withDependencies {
      $0.continuousClock = clock
      $0.syncEngine.sync = {
        // First pass: a success (arms the auto-dismiss). Second: a rejection
        // (must not inherit the success's now-cancelled dismiss handle).
        if syncCount.withValue({
          $0 += 1
          return $0
        }) == 1 {
          return SyncOutcome(accepted: 1, pulled: 0)
        }
        return SyncOutcome(rejections: [RejectedMutation(id: .generate(), reason: .unknownEntity)])
      }
    } operation: {
      let model = ListModel()
      await model.syncNow()
      #expect(model.pendingSummaryDismiss != nil)

      await model.syncNow()

      // The rejection summary is the lingering kind: the stale success-fade
      // handle must not survive to mark it transient, or a fresher failure
      // elsewhere (AppModel.deleteContainer's clearAutoDismissingSyncSummary
      // call) would silently wipe a real, unacknowledged rejection.
      #expect(model.pendingSummaryDismiss == nil)
      model.clearAutoDismissingSyncSummary()
      #expect(model.syncSummary != nil)
    }
  }

  // MARK: Offline sync banner (DO-119)

  @Test("a connectivity failure is a quiet, auto-dismissing offline notice, not 'Sync failed'")
  func connectivityFailureIsQuietOffline() async throws {
    let clock = TestClock()
    try await withDependencies {
      $0.continuousClock = clock
      $0.syncEngine.sync = { throw URLError(.notConnectedToInternet) }
    } operation: {
      let model = ListModel()
      await model.syncNow()

      // Offline phrasing (never synced yet), NOT the persistent "Sync failed"
      // alarm — and it auto-dismisses like a success, so a pending-dismiss
      // task is armed.
      #expect(model.syncSummary == "Offline — not synced yet.")
      #expect(model.pendingSummaryDismiss != nil)
      await clock.advance(by: .seconds(4))
      await model.pendingSummaryDismiss?.value
      #expect(model.syncSummary == nil)
    }
  }

  @Test("the live transport error (ApiClientError.transport) reads as offline, not a hard failure")
  func apiClientTransportErrorIsOffline() async throws {
    // The production path never throws a bare URLError to syncNow: the live
    // ApiClient flattens it into ApiClientError.transport, which SyncEngine
    // propagates unchanged. This is the representative production case.
    try await withDependencies {
      $0.continuousClock = TestClock()
      $0.syncEngine.sync = { throw ApiClientError.transport("Could not connect to the server.") }
    } operation: {
      let model = ListModel()
      await model.syncNow()

      #expect(model.syncSummary == "Offline — not synced yet.")
      #expect(model.pendingSummaryDismiss != nil)  // quiet: auto-dismisses
    }
  }

  @Test("consecutive distinct rejections both surface — a reject is never suppressed (§8.10)")
  func rejectionsAreNeverSuppressed() async throws {
    let reason = LockIsolated<SyncRejectionReason>(.unknownEntity)
    try await withDependencies {
      $0.continuousClock = TestClock()
      $0.syncEngine.sync = {
        SyncOutcome(rejections: [RejectedMutation(id: .generate(), reason: reason.value)])
      }
    } operation: {
      let model = ListModel()
      await model.syncNow()
      let first = try #require(model.syncSummary)

      // A different rejection on the very next sync (no clean sync between)
      // must still surface — the non-respawn guard covers transient offline /
      // error spam, never a discrete server reject.
      reason.setValue(.cycle)
      await model.syncNow()
      let second = try #require(model.syncSummary)
      #expect(second != first)
    }
  }

  @Test("a non-transient server error keeps the persistent 'Sync failed' banner")
  func serverErrorStaysPersistent() async throws {
    try await withDependencies {
      $0.continuousClock = TestClock()
      $0.syncEngine.sync = { throw ApiClientError.server(status: 500, body: "boom") }
    } operation: {
      let model = ListModel()
      await model.syncNow()

      #expect(model.syncSummary?.hasPrefix("Sync failed") == true)
      #expect(model.pendingSummaryDismiss == nil)  // persistent: no auto-dismiss
    }
  }

  @Test("the offline notice reports staleness from the last successful sync")
  func offlineNoticeReportsStaleness() async throws {
    let base = Date(timeIntervalSince1970: 1_000_000)
    let now = LockIsolated(base)
    let shouldFail = LockIsolated(false)
    try await withDependencies {
      $0.continuousClock = TestClock()
      $0.date = DateGenerator { now.value }
      $0.syncEngine.sync = {
        if shouldFail.value { throw URLError(.cannotConnectToHost) }
        return SyncOutcome(accepted: 1, pulled: 0)
      }
    } operation: {
      let model = ListModel()
      await model.syncNow()  // clean success sets lastSyncedAt = base

      // Ten minutes later the server is unreachable.
      now.setValue(base.addingTimeInterval(600))
      shouldFail.setValue(true)
      await model.syncNow()

      #expect(model.syncSummary == "Offline — last synced 10 minutes ago.")
    }
  }

  @Test("the same offline failure is not re-surfaced until a clean sync clears it")
  func offlineFailureDoesNotRespawn() async throws {
    let clock = TestClock()
    let outcome = LockIsolated<Result<SyncOutcome, any Error>>(
      .failure(URLError(.notConnectedToInternet))
    )
    try await withDependencies {
      $0.continuousClock = clock
      $0.syncEngine.sync = { try outcome.value.get() }
    } operation: {
      let model = ListModel()

      // First offline sync surfaces the notice.
      await model.syncNow()
      #expect(model.syncSummary?.hasPrefix("Offline") == true)

      // User dismisses it. A dismiss must NOT reset the suppression, or the
      // next background auto-sync would immediately re-pop the same notice.
      model.dismissSyncSummary()
      #expect(model.syncSummary == nil)

      // A second offline sync (same failure class) stays silent.
      await model.syncNow()
      #expect(model.syncSummary == nil)

      // A clean sync clears the guard...
      outcome.setValue(.success(SyncOutcome(accepted: 0, pulled: 0)))
      await model.syncNow()
      #expect(model.syncSummary?.hasPrefix("Synced") == true)

      // ...so a fresh offline failure is allowed to surface again.
      outcome.setValue(.failure(URLError(.timedOut)))
      await model.syncNow()
      #expect(model.syncSummary?.hasPrefix("Offline") == true)
    }
  }

  // MARK: Engage gating by project status (DO-95)

  @Test("an active project's action shows; an on-hold project's action is hidden")
  func activeProjectActionShowsOnHoldHides() async throws {
    let activeProject = Project(title: "Active project", status: .active)
    let onHoldProject = Project(title: "Held project", status: .onHold)
    try insert(activeProject)
    try insert(onHoldProject)
    try insert(Action(title: "Under active", status: .toDo, parent: .project(activeProject.id)))
    try insert(Action(title: "Under held", status: .toDo, parent: .project(onHoldProject.id)))

    let model = ListModel()
    try await model.load()

    let titles = model.engageActions.map(\.title)
    #expect(titles.contains("Under active"))
    #expect(!titles.contains("Under held"))
  }

  @Test("toggling a project's status reveals/hides its actions in engage")
  func togglingProjectStatusRevealsAndHides() async throws {
    let project = Project(title: "Held project", status: .onHold)
    try insert(project)
    try insert(Action(title: "Filed action", status: .toDo, parent: .project(project.id)))

    let model = ListModel()
    try await model.load()
    #expect(model.engageActions.isEmpty)

    try insert(Project(id: project.id, title: project.title, status: .active))
    try await model.load()

    #expect(model.engageActions.map(\.title) == ["Filed action"])
  }

  @Test("an active sub-project under an on-hold parent project is gated out (transitive)")
  func transitiveGateThroughOnHoldAncestorProject() async throws {
    let area = Area(title: "Health")
    let parentProject = Project(title: "Held parent", status: .onHold, parent: .area(area.id))
    let subProject = Project(
      title: "Active child",
      status: .active,
      parent: .project(parentProject.id)
    )
    try insert(area)
    try insert(parentProject)
    try insert(subProject)
    try insert(Action(title: "Deep action", status: .toDo, parent: .project(subProject.id)))

    let model = ListModel()
    try await model.load()

    #expect(!model.engageActions.map(\.title).contains("Deep action"))
  }

  @Test("area-parented and Triage actions are always visible") func areaAndTriageActionsVisible()
    async throws
  {
    let area = Area(title: "Health")
    try insert(area)
    try insert(Action(title: "Under area", status: .toDo, parent: .area(area.id)))
    try insert(Action(title: "Bare capture", status: .triage, parent: nil))

    let model = ListModel()
    try await model.load()

    let titles = model.engageActions.map(\.title)
    #expect(titles.contains("Under area"))
    #expect(titles.contains("Bare capture"))
  }

  @Test("a done project gates its actions out") func doneProjectGatesActionsOut() async throws {
    let project = Project(title: "Wrapped up", status: .done)
    try insert(project)
    try insert(Action(title: "Stragler", status: .toDo, parent: .project(project.id)))

    let model = ListModel()
    try await model.load()

    #expect(!model.engageActions.map(\.title).contains("Stragler"))
  }

  @Test("a terminal action status still drops out under an active project")
  func terminalActionStatusStillDropsOut() async throws {
    let project = Project(title: "Active project", status: .active)
    try insert(project)
    try insert(Action(title: "Already done", status: .done, parent: .project(project.id)))

    let model = ListModel()
    try await model.load()

    #expect(!model.engageActions.map(\.title).contains("Already done"))
  }

  @Test("an action under a tombstoned/unsynced parent project is gated out")
  func missingParentProjectGatesOut() async throws {
    // `status: .active` is essential: it's the only thing that could otherwise
    // admit the action, so this isolates the missing-parent branch (line 271)
    // from the Active-status gate above it — if that guard were loosened to
    // `return true`, this is the one test that would catch it.
    let project = Project(title: "Vanished", status: .active)
    try insert(project, tombstoned: true)
    try insert(Action(title: "Orphaned", status: .toDo, parent: .project(project.id)))

    let model = ListModel()
    try await model.load()

    #expect(!model.engageActions.map(\.title).contains("Orphaned"))
  }

  @Test("a corrupt project cycle gates the action out without hanging the walk")
  func containmentCycleGatesOutWithoutHanging() async throws {
    let a = Project(title: "A", status: .active)
    let b = Project(title: "B", status: .active, parent: .project(a.id))
    try insert(a)
    try insert(b)
    // Re-point A at B to close the cycle. The mutation layer forbids this, but
    // `insert` bypasses it — this exercises the pure gating walk's defense
    // against a malformed local state (the DAG invariant is normally enforced
    // upstream). Insert both projects acyclically first, then upsert A into the
    // cycle so neither insert ever references a not-yet-existing row.
    let aCyclic = Project(id: a.id, title: a.title, status: .active, parent: .project(b.id))
    try insert(aCyclic)
    try insert(Action(title: "Cycled", status: .toDo, parent: .project(a.id)))

    let model = ListModel()
    try await model.load()  // must return — the `visited` guard breaks the A→B→A walk

    #expect(!model.engageActions.map(\.title).contains("Cycled"))
  }

  // MARK: InheritanceTerm wiring (DO-45, wired end-to-end by this ticket)

  @Test(
    "an inherited area coefficient outranks a higher base priority — DO-45 is live in the running app"
  ) func inheritedCoefficientReordersEngageList() async throws {
    // Without ancestor-map wiring, InheritanceTerm always scores its
    // empty-map default (0), so "High priority" would win on priority alone
    // (coefficient 6 vs. "Low priority"'s 1, ages equal under the suite's
    // constant clock). Area's urgencyCoefficient (50) is set high enough
    // that, once wired, it outweighs that priority gap and flips the order —
    // proof the wiring is live, not merely present in the model.
    let plainArea = Area(title: "Plain area")
    let boostedArea = Area(title: "Boosted area", urgencyCoefficient: 50)
    try insert(plainArea)
    try insert(boostedArea)
    try insert(
      Action(title: "High priority", status: .toDo, priority: .high, parent: .area(plainArea.id))
    )
    try insert(
      Action(title: "Low priority", status: .toDo, priority: .low, parent: .area(boostedArea.id))
    )

    let model = ListModel()
    try await model.load()

    #expect(model.engageActions.map(\.title) == ["Low priority", "High priority"])

    // `urgency(for:)` — the per-row readout — reflects the same wiring: the
    // boosted, nominally-lower-priority action now scores higher.
    let boosted = try #require(model.engageActions.first { $0.title == "Low priority" })
    let plain = try #require(model.engageActions.first { $0.title == "High priority" })
    #expect(model.urgency(for: boosted) > model.urgency(for: plain))
  }

  // MARK: TagCoefficientTerm wiring (DO-47)

  @Test("a weighted tag outranks an equivalent untagged action — DO-47 is live in the running app")
  func taggedActionReordersEngageList() async throws {
    // Without tag-map wiring, TagCoefficientTerm always scores its empty-map
    // default (0), so two otherwise-identical low-priority actions would tie
    // and fall back to id order. A weighted tag (coefficient 20) flips that —
    // proof the wiring is live, not merely present in the model.
    let phone = Tag(name: "@phone", coefficient: 20)
    try insert(phone)
    let tagged = Action(title: "Tagged", status: .toDo, priority: .low)
    let untagged = Action(title: "Untagged", status: .toDo, priority: .low)
    try insert(tagged)
    try insert(untagged)
    try insert(TagMembership(actionID: tagged.id, tagID: phone.id))

    let model = ListModel()
    try await model.load()

    #expect(model.engageActions.map(\.title) == ["Tagged", "Untagged"])
    #expect(model.urgency(for: tagged) > model.urgency(for: untagged))
  }

  // MARK: BlockingTerm wiring (DO-46)

  @Test("a project's block propagates to its available action — DO-46 is live in the running app")
  func blockingProjectBoostsAvailableAction() async throws {
    // A project (which never appears in engage) blocks a third action. The
    // boost must propagate down to the blocking project's own available
    // action, outranking an equivalent action under an unrelated,
    // non-blocking project. Without context wiring (blocksLinks/actionsByID),
    // BlockingTerm always scores its empty-default 0, so this ordering would
    // not hold.
    let blockedTarget = Action(title: "Waiting on the blocker", status: .toDo)
    try insert(blockedTarget)
    let blockingProject = Project(title: "Blocking project", status: .active)
    let plainProject = Project(title: "Plain project", status: .active)
    try insert(blockingProject)
    try insert(plainProject)
    try insert(BlocksLink(from: .project(blockingProject.id), to: .action(blockedTarget.id)))
    let boosted = Action(
      title: "Under blocking project",
      status: .toDo,
      parent: .project(blockingProject.id)
    )
    let plain = Action(
      title: "Under plain project",
      status: .toDo,
      parent: .project(plainProject.id)
    )
    try insert(boosted)
    try insert(plain)

    let model = ListModel()
    try await model.load()

    #expect(model.engageActions.map(\.title).first == "Under blocking project")
    #expect(model.urgency(for: boosted) > model.urgency(for: plain))
  }

  // MARK: Engage gating by area status (DO-112) and full availability (DO-41/DO-42)

  @Test("DO-112: an active project under an on-hold area is gated out of engage")
  func activeProjectUnderOnHoldAreaGatedOut() async throws {
    // This is the exact DO-112 regression case: the ListFeature gate DO-41/42
    // replace used to return eligible the instant its walk reached an area,
    // never checking that area's own status.
    let area = Area(title: "On hold area", status: .onHold)
    let project = Project(title: "Active project", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)
    try insert(Action(title: "Deep under held area", status: .toDo, parent: .project(project.id)))

    let model = ListModel()
    try await model.load()

    #expect(!model.engageActions.map(\.title).contains("Deep under held area"))
  }

  @Test("DO-112: an active project under a retired area is gated out of engage")
  func activeProjectUnderRetiredAreaGatedOut() async throws {
    let area = Area(title: "Retired area", status: .retired)
    let project = Project(title: "Active project", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)
    try insert(
      Action(title: "Deep under retired area", status: .toDo, parent: .project(project.id))
    )

    let model = ListModel()
    try await model.load()

    #expect(!model.engageActions.map(\.title).contains("Deep under retired area"))
  }

  @Test("an action directly under an on-hold area is gated out (no project in between)")
  func actionDirectlyUnderOnHoldAreaGatedOut() async throws {
    let area = Area(title: "On hold area", status: .onHold)
    try insert(area)
    try insert(
      Action(title: "Filed straight under held area", status: .toDo, parent: .area(area.id))
    )

    let model = ListModel()
    try await model.load()

    #expect(!model.engageActions.map(\.title).contains("Filed straight under held area"))
  }

  @Test("a future-deferred action is hidden from engage until its defer date passes (DO-42)")
  func futureDeferredActionHiddenUntilAvailable() async throws {
    let base = Date(timeIntervalSince1970: 1_000_000)
    let area = Area(title: "Some area")
    try insert(area)
    try insert(
      Action(
        title: "Deferred",
        status: .toDo,
        parent: .area(area.id),
        deferDate: base.addingTimeInterval(86400)
      )
    )

    // Still before the defer date: hidden.
    try await withDependencies {
      $0.date = .constant(base)
    } operation: {
      let model = ListModel()
      try await model.load()
      #expect(!model.engageActions.map(\.title).contains("Deferred"))
    }

    // A day later — the exact same synced state, just `now` ticking forward —
    // it becomes available with no write at all, per DO-42's "recomputed on
    // input-change or time-tick" contract. This much only proves the pure
    // predicate recomputes correctly given a fresh read on a fresh model; see
    // `deferredActionBecomesVisibleFromTimeTickAlone` below for the live,
    // already-rendered case this test doesn't touch.
    try await withDependencies {
      $0.date = .constant(base.addingTimeInterval(86400))
    } operation: {
      let model = ListModel()
      try await model.load()
      #expect(model.engageActions.map(\.title).contains("Deferred"))
    }
  }

  @Test(
    "an idle, already-rendered engage list surfaces a newly-available deferred action from wall-clock time alone, with no write and no other observed state change"
  ) func deferredActionBecomesVisibleFromTimeTickAlone() async throws {
    let base = Date(timeIntervalSince1970: 1_000_000)
    let now = LockIsolated(base)
    let clock = TestClock()
    let area = Area(title: "Some area")
    try insert(area)
    try insert(
      Action(
        title: "Deferred",
        status: .toDo,
        parent: .area(area.id),
        deferDate: base.addingTimeInterval(86_400)
      )
    )

    try await withDependencies {
      $0.date = DateGenerator { now.value }
      $0.continuousClock = clock
    } operation: {
      let model = ListModel()
      try await model.load()
      #expect(!model.engageActions.map(\.title).contains("Deferred"))

      // Register an Observation dependency on `engageActions` the way a
      // SwiftUI `body` would, then assert that dependency actually
      // invalidates from the tick firing — not merely that re-reading the
      // property after moving `now` by hand happens to return a different
      // answer. That weaker check is exactly what the original version of
      // this test did (two separate `ListModel`s, each under its own fixed
      // clock): it proves the pure predicate recomputes on a fresh read, not
      // that a live model tells anything to re-read it.
      let invalidated = LockIsolated(false)
      withObservationTracking {
        _ = model.engageActions
      } onChange: {
        invalidated.setValue(true)
      }

      // Move the wall date and the scheduling clock together, matching the
      // scheduled boundary — no write, no sync, nothing else touched.
      now.setValue(base.addingTimeInterval(86_400))
      let tick = model.pendingBoundaryTick
      await clock.advance(by: .seconds(86_400))
      await tick?.value

      #expect(invalidated.value)
      #expect(model.engageActions.map(\.title).contains("Deferred"))
    }
  }

  @Test(
    "an ancestor project's future defer date arms the same wake timer as an action's own (DO-116): a non-deferred child resurfaces from wall-clock time alone, with no data mutation"
  ) func projectDeferBecomesVisibleFromTimeTickAlone() async throws {
    let base = Date(timeIntervalSince1970: 1_000_000)
    let now = LockIsolated(base)
    let clock = TestClock()
    let area = Area(title: "Some area")
    let project = Project(
      title: "Deferred project",
      status: .active,
      parent: .area(area.id),
      deferDate: base.addingTimeInterval(86_400)
    )
    try insert(area)
    try insert(project)
    // The child action itself carries no defer date — only its ancestor
    // project's does. Pre-DO-116, `rearmBoundaryTick` only ever scanned
    // action defer dates, so nothing would arm a timer for this at all.
    try insert(Action(title: "Child", status: .toDo, parent: .project(project.id)))

    try await withDependencies {
      $0.date = DateGenerator { now.value }
      $0.continuousClock = clock
    } operation: {
      let model = ListModel()
      try await model.load()
      #expect(!model.engageActions.map(\.title).contains("Child"))

      let invalidated = LockIsolated(false)
      withObservationTracking {
        _ = model.engageActions
      } onChange: {
        invalidated.setValue(true)
      }

      // Move the wall date and the scheduling clock together, matching the
      // project's defer date — no write, no sync, nothing else touched.
      now.setValue(base.addingTimeInterval(86_400))
      let tick = model.pendingBoundaryTick
      await clock.advance(by: .seconds(86_400))
      await tick?.value

      #expect(invalidated.value)
      #expect(model.engageActions.map(\.title).contains("Child"))
    }
  }

  @Test("a blocked action is hidden from engage; completing its blocker reveals it (DO-42)")
  func blockedActionHiddenUntilBlockerResolves() async throws {
    let area = Area(title: "Some area")
    try insert(area)
    let blocker = Action(title: "Blocker", status: .toDo, parent: .area(area.id))
    let blocked = Action(title: "Blocked", status: .toDo, parent: .area(area.id))
    try insert(blocker)
    try insert(blocked)
    try insert(BlocksLink(from: .action(blocker.id), to: .action(blocked.id)))

    let model = ListModel()
    try await model.load()
    #expect(model.engageActions.map(\.title).contains("Blocker"))
    #expect(!model.engageActions.map(\.title).contains("Blocked"))

    // Completing the blocker (a terminal status) releases the block — no
    // change to the `BlocksLink` row itself, matching how deletion still
    // leaves a "live" link row per §8.10's not-yet-landed cascade-delete.
    try insert(Action(id: blocker.id, title: blocker.title, status: .done, parent: .area(area.id)))
    try await model.load()

    #expect(model.engageActions.map(\.title).contains("Blocked"))
  }

  @Test(
    "an action blocking its own project (the single dependency primitive) hides every sibling action"
  ) func actionBlockingProjectHidesSiblingsInEngage() async throws {
    // PRD §8.5: "this one task blocks the rest" is expressed as a single
    // Action → Project block — there are no sequential/parallel containers.
    let area = Area(title: "Some area")
    let project = Project(title: "P", status: .active, parent: .area(area.id))
    try insert(area)
    try insert(project)
    // The gatekeeper is filed OUTSIDE the project it blocks (directly under
    // the area) — a task filed under the very project it gates would also be
    // a descendant of that (now-blocked) project and so unavailable itself,
    // which is a different, self-referential scenario this test isn't after.
    let gatekeeper = Action(title: "Gatekeeper", status: .toDo, parent: .area(area.id))
    let sibling = Action(title: "Blocked sibling", status: .toDo, parent: .project(project.id))
    try insert(gatekeeper)
    try insert(sibling)
    try insert(BlocksLink(from: .action(gatekeeper.id), to: .project(project.id)))

    let model = ListModel()
    try await model.load()

    #expect(model.engageActions.map(\.title).contains("Gatekeeper"))
    #expect(!model.engageActions.map(\.title).contains("Blocked sibling"))
  }

  // MARK: ViewSpec adoption — presets drive the engage list (DO-37)

  @Test("with no preset row the engage list falls back to the seeded Today view")
  func fallsBackToTodayWhenNoPresetRow() async throws {
    // No preset seeded here: `activeView` must still resolve to Today's
    // ViewSpec so the list evaluates rather than blanking. A single toDo
    // action is trivially in the top-urgency union, so it shows.
    let area = Area(title: "Some area")
    try insert(area)
    try insert(Action(title: "Only task", status: .toDo, parent: .area(area.id)))

    let model = ListModel()
    try await model.load()

    #expect(model.activeView == .today)
    #expect(model.engageActions.map(\.title) == ["Only task"])
  }

  @Test("the active preset defaults to seeded Today, and a stale selection degrades to it")
  func resolvedActivePresetDefaultsToToday() async throws {
    try insert(Preset.today)
    try insert(Preset(name: "Other", view: ViewSpec(), sortIndex: 1))

    let model = ListModel()
    try await model.load()

    // No explicit selection → Today (the pill highlighted on a fresh launch).
    #expect(model.resolvedActivePresetID == Preset.todayID)

    // A selection naming a preset that isn't in the store degrades back to
    // Today rather than blanking the list.
    model.selectPreset(.generate())
    #expect(model.resolvedActivePresetID == Preset.todayID)
  }

  @Test("switching to a preset with a narrow filter re-evaluates the engage list")
  func selectingPresetChangesTheView() async throws {
    let area = Area(title: "Some area")
    try insert(area)
    try insert(Action(title: "High one", status: .toDo, priority: .high, parent: .area(area.id)))
    try insert(Action(title: "Low one", status: .toDo, priority: .low, parent: .area(area.id)))

    // A user preset whose filter admits only high-priority actions.
    let highOnly = ViewSpec(
      filter: ViewFilter(
        match: .all,
        conditions: [.priority(SetMatch(op: .anyOf, values: [.high]))]
      )
    )
    let preset = Preset(name: "High only", view: highOnly, sortIndex: 1)
    try insert(Preset.today)
    try insert(preset)

    let model = ListModel()
    try await model.load()

    // Default (Today) shows both; both are in the top-urgency union.
    #expect(model.engageActions.map(\.title).sorted() == ["High one", "Low one"])

    model.selectPreset(preset.id)
    #expect(model.activeView == highOnly)
    #expect(model.engageActions.map(\.title) == ["High one"])
  }

  @Test("a preset with includeInbox off excludes Triage captures — evaluate owns admission (DO-37)")
  func presetIncludeInboxOffExcludesTriage() async throws {
    let area = Area(title: "Some area")
    try insert(area)
    try insert(Action(title: "Real task", status: .toDo, parent: .area(area.id)))
    try insert(Action(title: "Inbox capture", status: .triage, parent: nil))

    // An empty match-all filter admits everything the visibility gate passes;
    // `includeInbox: false` is the only thing that can drop the Triage item,
    // proving the gate closure carries no Triage escape of its own — admission
    // is entirely `evaluate`'s via the View flag.
    let noInbox = ViewSpec(filter: ViewFilter(match: .all, conditions: []), includeInbox: false)
    let preset = Preset(name: "No inbox", view: noInbox, sortIndex: 1)
    try insert(preset)

    let model = ListModel()
    model.selectPreset(preset.id)
    try await model.load()

    let titles = model.engageActions.map(\.title)
    #expect(titles.contains("Real task"))
    #expect(!titles.contains("Inbox capture"))
  }
}

// MARK: - Seed helpers

/// Write straight into the client store, bypassing the sync engine and
/// mutation validation — this suite is testing ``ListModel/engageActions``'s
/// gating logic, not mutation plumbing already covered elsewhere. Mirrors
/// ``AppFeatureTests/SidebarModelTests``'s `insert(_:)` idiom.
@MainActor private func insert(_ area: Area, tombstoned: Bool = false) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try AreaRecord.upsert { AreaRecord(area, tombstoned: tombstoned) }.execute(db)
  }
}

/// Write a project straight into the client store, bypassing the sync engine.
@MainActor private func insert(_ project: Project, tombstoned: Bool = false) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try ProjectRecord.upsert { ProjectRecord(project, tombstoned: tombstoned) }.execute(db)
  }
}

/// Write an action straight into the client store, bypassing the sync engine.
@MainActor private func insert(_ action: Action) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
}

/// Write a blocks link straight into the client store, bypassing the sync
/// engine — DO-42's "not blocked" seed data.
@MainActor private func insert(_ link: BlocksLink) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try BlocksLinkRecord.upsert { BlocksLinkRecord(link) }.execute(db) }
}

/// Write a tag straight into the client store, bypassing the sync engine —
/// DO-47's per-tag coefficient seed data. Qualified as `SharedModels.Tag`:
/// bare `Tag` is ambiguous against `Testing.Tag` in a file that imports both.
@MainActor private func insert(_ tag: SharedModels.Tag) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try TagRecord.upsert { TagRecord(tag) }.execute(db) }
}

/// Write a tag membership straight into the client store, bypassing the sync
/// engine.
@MainActor private func insert(_ membership: TagMembership) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try TagMembershipRecord.upsert { TagMembershipRecord(membership) }.execute(db)
  }
}

/// Write a preset straight into the client store, bypassing the sync engine —
/// DO-37's active-View seed data.
@MainActor private func insert(_ preset: Preset) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try PresetRecord.upsert { PresetRecord(preset) }.execute(db) }
}
