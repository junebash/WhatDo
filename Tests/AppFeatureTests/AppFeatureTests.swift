import ApiClient
import Clocks
import DatabaseClient
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing
import ViewSpec

@testable import AppFeature

/// Smoke tests proving the composition root wires up: swapping in a
/// test/in-memory dependency stack (rather than the live one) still yields a
/// fully working object graph — the "previewable app" half of the done-when.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  // A never-advanced clock parks the ListModel's debounced auto-sync; these
  // smoke tests drive sync explicitly via syncOnActivate() instead.
  .dependency(\.continuousClock, TestClock()),
  .dependencies { try $0.bootstrapDatabase() },
  .timeLimit(.minutes(1))
) struct AppFeatureTests {
  @Test("AppModel defaults to the Engage view with the inspector closed")
  func defaultsToEngageWithInspectorClosed() {
    let model = AppModel()

    #expect(model.selectedView == .engage)
    #expect(model.isInspectorPresented == false)
  }

  @Test("constructing AppModel composes a working ListModel against the test stack")
  func constructsGraph() async throws {
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
    } operation: {
      let model = AppModel()

      // The composed list model is a working ListModel: adding a task through
      // it round-trips through DatabaseClient/SyncEngine like ListFeature's own
      // tests exercise directly.
      model.list.newActionTitle = "Prove the graph"
      model.list.addAction()
      try await model.list.load()

      #expect(model.list.engageActions.map(\.title) == ["Prove the graph"])
      #expect(model.bannerMessage == nil)
    }
  }

  @Test("syncOnActivate runs a sync pass and surfaces its outcome as the banner message")
  func syncOnActivateSurfacesOutcome() async throws {
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
    } operation: {
      let model = AppModel()

      await model.syncOnActivate()

      let banner = try #require(model.bannerMessage)
      #expect(banner.contains("Synced"))
    }
  }

  @Test(
    """
    DO-114: syncThenSeedOnActivate runs sync BEFORE seed — a device joining an existing \
    account never pushes a default Today ahead of learning the account's own (renamed) one
    """
  ) func seedRunsAfterSyncSoAnExistingAccountsPresetIsNeverClobbered() async throws {
    // Simulate joining an account that already has a customized Today, seeded
    // from another device before this one ever ran.
    let accountsToday = Preset(
      id: Preset.todayID,
      name: "Renamed by another device",
      view: .today,
      sortIndex: 0,
      isSeeded: true
    )
    var createAccountsToday = Mutation.create(accountsToday)
    createAccountsToday.sequence = 1

    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [
        .success(
          PullResponse(mutations: [createAccountsToday], cursor: PullCursor(lastSequence: 1))
        )
      ])
    } operation: {
      let model = AppModel()

      await model.syncThenSeedOnActivate()

      @Dependency(\.defaultDatabase) var database
      @Dependency(\.databaseClient) var databaseClient

      // The account's real Today survived untouched...
      let preset = try await database.read { db in
        try PresetRecord.find(Preset.todayID.rawValue).fetchOne(db)
      }
      #expect(preset?.name == "Renamed by another device")

      // ...because seeding saw it already there and never queued a default
      // create to clobber it. (If sync ran AFTER seed instead, this would
      // fail: a default `createPreset` would sit in the outbox.)
      let pending = try databaseClient.pendingMutations()
      #expect(
        !pending.contains {
          if case .createPreset = $0.operation { return true } else { return false }
        }
      )
    }
  }

  @Test(
    """
    DO-114: an offline first launch still seeds — the pull fails, but seedDefaultsIfNeeded \
    runs anyway and queues the default create, the exact state the create-fold's no-op makes safe
    """
  ) func offlineFirstLaunchStillSeeds() async throws {
    try await withDependencies {
      // A fully-offline first launch: the launch pull throws, so
      // ``syncOnActivate()`` surfaces a failure and materializes nothing.
      $0.apiClient = .mock(pullResponses: [.failure(.transport("offline"))])
    } operation: {
      let model = AppModel()

      await model.syncThenSeedOnActivate()

      // Seeding is *not* gated on sync success — ``ListModel/syncNow()`` swallows
      // the transport error rather than rethrowing — so the default entities are
      // seeded into the outbox despite the failed sync. This is the precise
      // offline state that, pre-DO-114, could later clobber an existing account's
      // renamed Today once it synced. The safety net is no longer this ordering
      // (which is defeated here) but the create-fold's first-create-wins no-op,
      // proven at the fold level in the SharedMutations / ServerDatabase /
      // DatabaseClient suites.
      @Dependency(\.databaseClient) var databaseClient
      let pending = try databaseClient.pendingMutations()
      #expect(
        pending.contains {
          if case .createPreset = $0.operation { return true } else { return false }
        }
      )
    }
  }

  @Test("a rejected sync surfaces non-blockingly through the banner, never thrown")
  func rejectionSurfacesThroughBanner() async throws {
    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [
          .success(
            PushResponse(
              accepted: [],
              rejected: [
                RejectedMutation(id: EntityID<Mutation>.generate(), reason: .unknownEntity)
              ],
              cursor: .initial
            )
          )
        ],
        pullResponses: [
          .success(PullResponse(mutations: [], cursor: .initial)),
          .success(PullResponse(mutations: [], cursor: .initial)),
        ]
      )
    } operation: {
      let model = AppModel()
      model.list.newActionTitle = "Will be rejected"
      model.list.addAction()

      await model.syncOnActivate()

      let banner = try #require(model.bannerMessage)
      #expect(banner.contains("rolled back"))
    }
  }

  // MARK: DO-32 quick-capture sheet

  @Test("presentCapture and cancelCapture toggle the sheet's presentation")
  func presentAndCancelCaptureToggle() {
    let model = AppModel()

    model.presentCapture()
    #expect(model.capture != nil)

    model.cancelCapture()
    #expect(model.capture == nil)
  }

  @Test("presentCapture mints a fresh draft every time, never a stale one")
  func presentCaptureMintsFreshDraft() {
    let model = AppModel()

    model.presentCapture()
    model.capture?.title = "stale"
    model.cancelCapture()

    model.presentCapture()

    // Guards against a regression to a long-lived singleton `CaptureModel`
    // that would leak the prior draft into the next presentation.
    #expect(model.capture?.title == "")
  }

  @Test("presentCapture while the sheet is already up preserves the in-progress draft")
  func presentCaptureIsReentrancySafe() {
    let model = AppModel()

    model.presentCapture()
    model.capture?.title = "Half-typed thought"

    // The ⌘N menu command stays enabled behind the window-modal sheet on
    // macOS, so a habitual second press must not swap in a fresh model and
    // silently drop what the user has typed.
    model.presentCapture()

    #expect(model.capture?.title == "Half-typed thought")
  }

  @Test("a second commitCapture is a structural no-op — exactly one write lands")
  func doubleCommitCaptureWritesOnce() async throws {
    @Dependency(\.databaseClient) var databaseClient

    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let model = AppModel()

      model.presentCapture()
      model.capture?.title = "Once only"

      // Return can fire both the title field's `.onSubmit` and the sheet's
      // default-action button, spawning two commits. The first nils `capture`
      // before any suspension, so the second dies at the nil-guard.
      await model.commitCapture()
      await model.commitCapture()

      #expect(model.capture == nil)
      let pendingWrites = try databaseClient.pendingMutations().count
      #expect(pendingWrites == 1)
    }
  }

  @Test("committing a capture writes it, syncs, and it appears in the engage list")
  func commitCaptureWritesSyncsAndAppearsInEngageList() async throws {
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
      // The capture write leaves a mutation in the outbox, so unlike the bare
      // `syncOnActivate` smoke test above this pass has something to push;
      // pin the outcome so the banner assertion is deterministic.
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let model = AppModel()

      model.presentCapture()
      model.capture?.title = "Ship DO-32"
      await model.commitCapture()

      #expect(model.capture == nil)

      try await model.list.load()
      #expect(model.list.engageActions.map(\.title).contains("Ship DO-32"))

      let banner = try #require(model.bannerMessage)
      #expect(banner.contains("Synced"))
    }
  }

  @Test("commitCapture on a write failure leaves the sheet open with the error surfaced")
  func commitCaptureOnWriteFailureLeavesSheetOpen() async throws {
    struct SomeError: Error {}

    await withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = AppModel()

      model.presentCapture()
      model.capture?.title = "Doomed capture"
      await model.commitCapture()

      #expect(model.capture != nil)
      #expect(model.capture?.errorMessage != nil)
    }
  }

  // MARK: DO-31 on-screen capture

  @Test(
    "capture is reachable from every top-level screen — presentCapture is not screen-gated",
    arguments: SidebarDestination.allCases
  ) func captureReachableFromEveryScreen(destination: SidebarDestination) {
    let model = AppModel()
    model.selectedView = destination

    // DO-31 places one capture affordance on the shared app-chrome toolbar so
    // it is one click away regardless of which top-level surface is showing.
    // This pins the model-level half of that guarantee: presenting capture
    // must never depend on `selectedView`. (The button's actual on-screen
    // presence is a UI fact this model-level suite can't assert — see the
    // design doc §5.)
    model.presentCapture()

    #expect(model.capture != nil)
  }

  // MARK: DO-122 iOS tab-bar reachability

  @Test(
    "every SidebarDestination is either an iOS primary tab or a More-tab secondary — none fall through"
  ) func everyDestinationIsPlacedOnIOS() {
    let primary = Set(SidebarDestination.iOSPrimaryTabs)
    let secondary = Set(SidebarDestination.iOSSecondaryDestinations)

    // The DO-122 dead-state guard, pinned as data: this is what makes a
    // destination unreachable on iOS structurally impossible rather than
    // something a future case addition could silently reintroduce (the way
    // `.tags`/`.settings` went unreachable after DO-20/DO-21 landed with no
    // corresponding shell update).
    #expect(primary.union(secondary) == Set(SidebarDestination.allCases))
    // And no destination is double-booked onto both a primary tab and the
    // More tab — `AppTabView.Tab` assumes the two sets are disjoint when it
    // normalizes `model.selectedView` into a tab selection.
    #expect(primary.isDisjoint(with: secondary))
  }

  @Test("Tags and Settings ride the More tab, not a primary tab") func tagsAndSettingsAreSecondary()
  {
    #expect(!SidebarDestination.iOSPrimaryTabs.contains(.tags))
    #expect(!SidebarDestination.iOSPrimaryTabs.contains(.settings))
    #expect(SidebarDestination.iOSSecondaryDestinations.contains(.tags))
    #expect(SidebarDestination.iOSSecondaryDestinations.contains(.settings))
  }

  @Test("the More tab's fallback destination always exists — the tab can never render nothing")
  func moreTabHasAFallbackDestination() {
    // `AppTabView.selectedTab`'s setter falls back to
    // `moreDestinations.first` whenever `model.selectedView` isn't already a
    // secondary destination; that fallback is only safe if the array is
    // never empty. Pinned here since `AppTabView` itself is `#if os(iOS)`
    // and can't be exercised by this (macOS) test target.
    #expect(!SidebarDestination.iOSSecondaryDestinations.isEmpty)
  }

  // MARK: DO-29 inbox → clarify entry point

  @Test("selecting Clarify on an inbox action stages it for the DO-28 clarify flow")
  func beginClarifyStagesTheAction() {
    let model = AppModel()
    let action = Action(title: "Needs filing", status: .triage)

    model.beginClarify(action)

    #expect(model.clarify?.action.id == action.id)
  }

  @Test("presentCapture is a no-op while a clarify is pending — the window can host only one sheet")
  func presentCaptureIsNoOpWhileClarifyPending() {
    let model = AppModel()
    let action = Action(title: "Needs filing", status: .triage)
    model.beginClarify(action)

    // Regression: without this guard, ⌘N after tapping Clarify would set
    // `model.capture` alongside the still-non-nil `clarify`, and AppKit would
    // silently fail to present a second sheet on the same window until the
    // clarify sheet was dismissed.
    model.presentCapture()

    #expect(model.capture == nil)
    #expect(model.clarify?.action.id == action.id)
  }

  @Test("beginClarify is a no-op while capture is presented — the window can host only one sheet")
  func beginClarifyIsNoOpWhileCapturePresented() {
    let model = AppModel()
    model.presentCapture()
    let action = Action(title: "Needs filing", status: .triage)

    // Mirror of the guard above, for the opposite ordering: capture opened
    // first, then a Clarify tap must not stage a second, unpresentable sheet.
    model.beginClarify(action)

    #expect(model.capture != nil)
    #expect(model.clarify == nil)
  }

  // MARK: DO-93 container creation

  @Test("presentContainerCreate and cancelContainerCreate toggle the sheet")
  func presentAndCancelContainerCreateToggle() {
    let model = AppModel()
    model.presentContainerCreate(.area)
    #expect(model.containerCreate != nil)
    #expect(model.containerCreate?.kind == .area)
    model.cancelContainerCreate()
    #expect(model.containerCreate == nil)
  }

  @Test("presentContainerCreate mints a fresh draft every time")
  func presentContainerCreateMintsFreshDraft() {
    let model = AppModel()
    model.presentContainerCreate(.area)
    model.containerCreate?.title = "stale"
    model.cancelContainerCreate()
    model.presentContainerCreate(.area)
    #expect(model.containerCreate?.title == "")
  }

  @Test("presentContainerCreate while already up preserves the in-progress draft")
  func presentContainerCreateIsReentrancySafe() {
    let model = AppModel()
    model.presentContainerCreate(.project)
    model.containerCreate?.title = "Half-typed"
    model.presentContainerCreate(.project)
    #expect(model.containerCreate?.title == "Half-typed")
  }

  @Test("presentCapture is a no-op while container-create is pending")
  func presentCaptureIsNoOpWhileContainerCreatePending() {
    let model = AppModel()
    model.presentContainerCreate(.area)
    model.presentCapture()
    #expect(model.capture == nil)
    #expect(model.containerCreate != nil)
  }

  @Test("presentContainerCreate is a no-op while capture is presented")
  func presentContainerCreateIsNoOpWhileCapturePresented() {
    let model = AppModel()
    model.presentCapture()
    model.presentContainerCreate(.area)
    #expect(model.capture != nil)
    #expect(model.containerCreate == nil)
  }

  @Test("presentContainerCreate is a no-op while a clarify is pending")
  func presentContainerCreateIsNoOpWhileClarifyPending() {
    let model = AppModel()
    let action = Action(title: "Needs filing", status: .triage)
    model.beginClarify(action)
    model.presentContainerCreate(.project)
    #expect(model.clarify?.action.id == action.id)
    #expect(model.containerCreate == nil)
  }

  @Test("beginClarify is a no-op while container-create is pending")
  func beginClarifyIsNoOpWhileContainerCreatePending() {
    let model = AppModel()
    model.presentContainerCreate(.area)
    let action = Action(title: "Needs filing", status: .triage)
    model.beginClarify(action)
    #expect(model.containerCreate != nil)
    #expect(model.clarify == nil)
  }

  // MARK: DO-28 clarify commit

  @Test("committing a clarify writes it, syncs, and the action leaves the inbox")
  func commitClarifyWritesSyncsAndLeavesInbox() async throws {
    @Dependency(\.defaultDatabase) var database
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let action = Action(title: "Needs filing", status: .triage)
      try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      }
      let area = Area(title: "Health")
      try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

      let model = AppModel()
      model.beginClarify(action)
      try await model.clarify?.picker.load()
      model.clarify?.picker.selection = .area(area.id)

      await model.commitClarify()

      #expect(model.clarify == nil)

      try await model.inbox.load()
      #expect(model.inbox.triageActions.map(\.id).contains(action.id) == false)
    }
  }

  @Test("committing a convert appears as a Project in the sidebar tree")
  func commitConvertAppearsInSidebar() async throws {
    @Dependency(\.defaultDatabase) var database
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let action = Action(title: "Ship the launch", status: .triage)
      try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      }

      let model = AppModel()
      model.beginClarify(action)
      model.clarify?.convertToProject = true

      await model.commitClarify()

      #expect(model.clarify == nil)
      try await model.sidebar.load()
      #expect(model.sidebar.containerTree.map(\.title).contains("Ship the launch"))
    }
  }

  @Test("a second commitClarify after success is a structural no-op — exactly one write lands")
  func doubleCommitClarifyWritesOnce() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let action = Action(title: "Needs filing", status: .triage)
      try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      }

      let model = AppModel()
      model.beginClarify(action)
      model.clarify?.convertToProject = true

      await model.commitClarify()
      await model.commitClarify()

      #expect(model.clarify == nil)
      let pendingWrites = try databaseClient.pendingMutations().count
      #expect(pendingWrites == 1)
    }
  }

  @Test("commitClarify on a write failure leaves the sheet open with the error surfaced")
  func commitClarifyOnWriteFailureLeavesSheetOpen() async throws {
    struct SomeError: Error {}
    @Dependency(\.defaultDatabase) var database
    let action = Action(title: "Needs filing", status: .triage)
    try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }

    await withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = AppModel()
      model.beginClarify(action)
      model.clarify?.convertToProject = true

      await model.commitClarify()

      #expect(model.clarify != nil)
      #expect(model.clarify?.errorMessage != nil)
    }
  }

  @Test("a second commitContainerCreate is a structural no-op — exactly one write lands")
  func doubleCommitContainerCreateWritesOnce() async throws {
    @Dependency(\.databaseClient) var databaseClient
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let model = AppModel()
      model.presentContainerCreate(.area)
      model.containerCreate?.title = "Once only"

      await model.commitContainerCreate()
      await model.commitContainerCreate()

      #expect(model.containerCreate == nil)
      let pendingWrites = try databaseClient.pendingMutations().count
      #expect(pendingWrites == 1)
    }
  }

  @Test("committing a container create writes it, syncs, and it appears in the sidebar tree")
  func commitContainerCreateWritesSyncsAndAppearsInSidebar() async throws {
    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
    } operation: {
      let model = AppModel()
      model.presentContainerCreate(.area)
      model.containerCreate?.title = "Health"
      await model.commitContainerCreate()

      #expect(model.containerCreate == nil)
      try await model.sidebar.load()
      #expect(model.sidebar.containerTree.map(\.title).contains("Health"))

      let banner = try #require(model.bannerMessage)
      #expect(banner.contains("Synced"))
    }
  }

  @Test("commitContainerCreate on a write failure leaves the sheet open with the error surfaced")
  func commitContainerCreateOnWriteFailureLeavesSheetOpen() async throws {
    struct SomeError: Error {}
    await withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = AppModel()
      model.presentContainerCreate(.project)
      model.containerCreate?.title = "Doomed project"
      await model.commitContainerCreate()

      #expect(model.containerCreate != nil)
      #expect(model.containerCreate?.errorMessage != nil)
    }
  }

  // MARK: DO-94 selection derivation / reset

  @Test("selectedAction is nil when selectedActionID is nil") func selectedActionNilWhenIDNil() {
    let model = AppModel()

    #expect(model.selectedActionID == nil)
    #expect(model.selectedAction == nil)
  }

  @Test(
    "selectedAction resolves the live snapshot from list.actionRecords, including a just-edited field"
  ) func selectedActionResolvesLiveSnapshot() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = Action(title: "Original title", status: .toDo, parent: nil)
    try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }

    let model = AppModel()
    try await model.list.load()
    model.selectedActionID = action.id

    #expect(model.selectedAction?.title == "Original title")

    // A field write lands (bypassing the selection model, mirroring a sync
    // pull or another surface's edit) — selectedAction must re-resolve, not
    // return a cached snapshot.
    try await database.write { db in
      try ActionRecord.where { $0.id.eq(action.id.rawValue) }.update { $0.title = "Edited title" }
        .execute(db)
    }
    try await model.list.load()

    #expect(model.selectedAction?.title == "Edited title")
  }

  @Test("selectedAction is nil when selectedActionID names a tombstoned action")
  func selectedActionNilForTombstonedAction() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = Action(title: "Gone", status: .toDo)
    try await database.write { db in
      try ActionRecord.upsert { ActionRecord(action, tombstoned: true) }.execute(db)
    }

    let model = AppModel()
    try await model.list.load()
    model.selectedActionID = action.id

    #expect(model.selectedAction == nil)
  }

  @Test("setting selectedActionID to a different id resets actionFields and opens the inspector")
  func settingDifferentSelectedIDResetsActionFields() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }
    let first = Action(title: "First", status: .toDo, parent: .area(area.id))
    let second = Action(title: "Second", status: .triage, parent: nil)
    try await database.write { db in
      try ActionRecord.upsert { ActionRecord(first) }.execute(db)
      try ActionRecord.upsert { ActionRecord(second) }.execute(db)
    }

    let model = AppModel()
    try await model.list.load()
    model.selectedActionID = first.id
    #expect(model.isInspectorPresented == true)

    model.actionFields.beginCreateContainer(.area)
    model.actionFields.errorMessage = "stale"

    model.selectedActionID = second.id

    #expect(model.actionFields.containerCreate == nil)
    #expect(model.actionFields.errorMessage == nil)
    #expect(model.actionFields.picker.selection == nil)
    #expect(model.isInspectorPresented == true)
  }

  @Test("setting selectedActionID to the same id is a no-op for actionFields")
  func settingSameSelectedIDDoesNotResetActionFields() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = Action(title: "Needs filing", status: .triage)
    try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }

    let model = AppModel()
    try await model.list.load()
    model.selectedActionID = action.id
    model.actionFields.beginCreateContainer(.area)
    model.actionFields.containerCreate?.title = "Half-typed"

    // A re-click on the already-selected row must not wipe in-progress state.
    model.selectedActionID = action.id

    #expect(model.actionFields.containerCreate?.title == "Half-typed")
  }

  @Test("re-selecting the same row after the inspector is dismissed reopens it")
  func inspectorReopensAfterDismissOnSameRow() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = Action(title: "Inspect me", status: .triage)
    try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }

    let model = AppModel()
    try await model.list.load()
    model.selectedActionID = action.id
    #expect(model.isInspectorPresented == true)

    // Simulate the iOS swipe-dismiss: the `.inspector` binding writes false,
    // and AppTabView's `.onChange` routes it here.
    model.inspectorWasDismissed()
    #expect(model.isInspectorPresented == false)
    #expect(model.selectedActionID == nil)

    // Re-tapping the SAME row must reopen the pane — the bug was that the didSet
    // guard made this a no-op while selectedActionID still held the old id.
    model.selectedActionID = action.id
    #expect(model.isInspectorPresented == true)
  }

  // MARK: DO-22 container selection / mutual exclusion

  @Test("selectedContainer is nil when selectedContainerNode is nil")
  func selectedContainerNilWhenNodeNil() {
    let model = AppModel()

    #expect(model.selectedContainerNode == nil)
    #expect(model.selectedContainer == nil)
  }

  @Test("selecting a Project resolves selectedContainer and opens the inspector")
  func selectingProjectResolvesContainerAndOpensInspector() async throws {
    @Dependency(\.defaultDatabase) var database
    let project = Project(title: "Q3 launch", status: .active)
    try await database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
    }

    let model = AppModel()
    try await model.sidebar.load()
    model.selectedContainerNode = .project(project.id)

    #expect(model.isInspectorPresented == true)
    if case .project(let resolved) = model.selectedContainer {
      #expect(resolved.title == "Q3 launch")
    } else {
      Issue.record("expected a resolved project")
    }
  }

  @Test("selecting a container clears any selected action — the inspector shows exactly one")
  func selectingContainerClearsSelectedAction() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = Action(title: "Needs filing", status: .triage)
    let area = Area(title: "Health")
    try await database.write { db in
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
    }

    let model = AppModel()
    try await model.list.load()
    try await model.sidebar.load()
    model.selectedActionID = action.id
    #expect(model.selectedActionID != nil)

    model.selectedContainerNode = .area(area.id)

    #expect(model.selectedActionID == nil)
    #expect(model.selectedContainerNode == .area(area.id))
  }

  @Test("selecting an action clears any selected container — the inspector shows exactly one")
  func selectingActionClearsSelectedContainer() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = Action(title: "Needs filing", status: .triage)
    let area = Area(title: "Health")
    try await database.write { db in
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
    }

    let model = AppModel()
    try await model.list.load()
    try await model.sidebar.load()
    model.selectedContainerNode = .area(area.id)
    #expect(model.selectedContainerNode != nil)

    model.selectedActionID = action.id

    #expect(model.selectedContainerNode == nil)
    #expect(model.selectedActionID == action.id)
  }

  @Test("setting selectedContainerNode to a different node resets containerDetail")
  func settingDifferentContainerNodeResetsContainerDetail() async throws {
    @Dependency(\.defaultDatabase) var database
    let firstArea = Area(title: "Health")
    let secondArea = Area(title: "Finances")
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(firstArea) }.execute(db)
      try AreaRecord.upsert { AreaRecord(secondArea) }.execute(db)
    }

    let model = AppModel()
    try await model.sidebar.load()
    model.selectedContainerNode = .area(firstArea.id)
    model.containerDetail.beginCreateContainer(.area)
    model.containerDetail.errorMessage = "stale"

    model.selectedContainerNode = .area(secondArea.id)

    #expect(model.containerDetail.containerCreate == nil)
    #expect(model.containerDetail.errorMessage == nil)
  }

  @Test("setting selectedContainerNode to the same node is a no-op for containerDetail")
  func settingSameContainerNodeDoesNotResetContainerDetail() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

    let model = AppModel()
    try await model.sidebar.load()
    model.selectedContainerNode = .area(area.id)
    model.containerDetail.beginCreateContainer(.area)
    model.containerDetail.containerCreate?.title = "Half-typed"

    // A re-click on the already-selected row must not wipe in-progress state.
    model.selectedContainerNode = .area(area.id)

    #expect(model.containerDetail.containerCreate?.title == "Half-typed")
  }

  // MARK: DO-22 child counts

  @Test(
    "selectedContainerChildCounts counts direct sub-areas, sub-projects, and actions under an Area"
  ) func selectedContainerChildCountsForArea() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    let subArea = Area(title: "Fitness", parent: area.id)
    let project = Project(title: "Run a 5k", parent: .area(area.id))
    let action = Action(title: "Buy shoes", status: .toDo, parent: .area(area.id))
    // A grandchild and an unrelated sibling must NOT be counted — only direct
    // children of `area` itself.
    let grandchildAction = Action(title: "Lace up", status: .toDo, parent: .project(project.id))
    let unrelatedArea = Area(title: "Finances")
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
      try AreaRecord.upsert { AreaRecord(subArea) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      try ActionRecord.upsert { ActionRecord(grandchildAction) }.execute(db)
      try AreaRecord.upsert { AreaRecord(unrelatedArea) }.execute(db)
    }

    let model = AppModel()
    try await model.sidebar.load()
    try await model.list.load()
    model.selectedContainerNode = .area(area.id)

    let counts = try #require(model.selectedContainerChildCounts)
    #expect(counts.areas == 1)
    #expect(counts.projects == 1)
    #expect(counts.actions == 1)
  }

  @Test(
    "selectedContainerChildCounts counts direct sub-projects and actions under a Project; areas is always 0"
  ) func selectedContainerChildCountsForProject() async throws {
    @Dependency(\.defaultDatabase) var database
    let project = Project(title: "Q3 launch")
    let subProject = Project(title: "Sub-project", parent: .project(project.id))
    let action = Action(title: "Draft the plan", status: .toDo, parent: .project(project.id))
    try await database.write { db in
      try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(subProject) }.execute(db)
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
    }

    let model = AppModel()
    try await model.sidebar.load()
    try await model.list.load()
    model.selectedContainerNode = .project(project.id)

    let counts = try #require(model.selectedContainerChildCounts)
    #expect(counts.areas == 0)
    #expect(counts.projects == 1)
    #expect(counts.actions == 1)
  }

  @Test("selectedContainerChildCounts is nil when nothing is selected")
  func selectedContainerChildCountsNilWhenNoSelection() {
    let model = AppModel()
    #expect(model.selectedContainerChildCounts == nil)
  }

  // MARK: - DO-19: container cascade delete

  @Test(
    "liveDescendantCount walks a multi-level subtree (area -> project -> action), counting every descendant regardless of depth"
  ) func liveDescendantCountWalksMultiLevelSubtree() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", parent: .area(area.id))
    let action = Action(title: "Buy shoes", status: .toDo, parent: .project(project.id))
    // An unrelated sibling subtree must NOT be counted.
    let otherArea = Area(title: "Finances")
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      try AreaRecord.upsert { AreaRecord(otherArea) }.execute(db)
    }

    let model = AppModel()
    try await model.list.load()

    #expect(model.liveDescendantCount(of: .area(area.id)) == 2)
    #expect(model.liveDescendantCount(of: .project(project.id)) == 1)
  }

  @Test("liveDescendantCount is 0 for a childless container")
  func liveDescendantCountZeroForChildlessContainer() async throws {
    @Dependency(\.defaultDatabase) var database
    let project = Project(title: "Solo project")
    try await database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
    }

    let model = AppModel()
    try await model.list.load()

    #expect(model.liveDescendantCount(of: .project(project.id)) == 0)
  }

  @Test(
    "deleteContainer on a multi-level subtree (area -> project -> action) tombstones every descendant plus the target, syncs, and clears the matching container selection"
  ) func deleteContainerCascadesMultiLevelSubtreeAndClearsSelection() async throws {
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.databaseClient) var databaseClient
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", parent: .area(area.id))
    let action = Action(title: "Buy shoes", status: .toDo, parent: .project(project.id))
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
    }

    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [.success(PushResponse(accepted: [], rejected: [], cursor: .initial))],
        pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))]
      )
    } operation: {
      let model = AppModel()
      try await model.list.load()
      try await model.sidebar.load()
      model.selectedContainerNode = .area(area.id)

      let deleted = await model.deleteContainer(.area(area.id))

      #expect(deleted == true)
      #expect(model.selectedContainerNode == nil)
      // The banner reflects the explicit post-delete sync nudge, proving the
      // deletion actually reached ``ListModel/syncNow()`` rather than sitting
      // only in the local optimistic write.
      #expect(model.bannerMessage?.contains("Synced") == true)

      let mutations = try databaseClient.pendingMutations()
      #expect(mutations.count == 3)
      #expect(mutations.allSatisfy { if case .delete = $0.operation { true } else { false } })
      // Descendants first, target last (CascadeDelete's own ordering contract).
      #expect(Set(mutations[0..<2].map(\.entityID)) == [project.id.rawValue, action.id.rawValue])
      #expect(mutations.last?.entityID == area.id.rawValue)

      let areaRow = try await database.read { try AreaRecord.find(area.id.rawValue).fetchOne($0) }
      #expect(areaRow?.tombstoned == true)
      let projectRow = try await database.read {
        try ProjectRecord.find(project.id.rawValue).fetchOne($0)
      }
      #expect(projectRow?.tombstoned == true)
      let actionRow = try await database.read {
        try ActionRecord.find(action.id.rawValue).fetchOne($0)
      }
      #expect(actionRow?.tombstoned == true)
    }
  }

  @Test(
    "deleteContainer clears selectedActionID when the selected action is a descendant of the deleted subtree, even though the container being deleted wasn't the inspector's own selection"
  ) func deleteContainerClearsSelectedActionInsideDeletedSubtree() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    let project = Project(title: "Run a 5k", parent: .area(area.id))
    let action = Action(title: "Buy shoes", status: .toDo, parent: .project(project.id))
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
    }

    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [.success(PushResponse(accepted: [], rejected: [], cursor: .initial))],
        pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))]
      )
    } operation: {
      let model = AppModel()
      try await model.list.load()
      // The action is selected from Engage, not via the inspector's container
      // browsing — `selectedContainerNode` stays nil the whole time, exactly
      // like a sidebar context-menu delete triggered on an unrelated row.
      model.selectedActionID = action.id
      #expect(model.selectedContainerNode == nil)

      _ = await model.deleteContainer(.area(area.id))

      #expect(model.selectedActionID == nil)
    }
  }

  @Test(
    "DO-113: deleting a container cascades ReferenceCascade cleanup for a descendant action's tag membership"
  ) func deleteContainerCascadesReferenceCleanupForDescendant() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    let action = Action(title: "Buy shoes", status: .toDo, parent: .area(area.id))
    let tag = SharedModels.Tag(name: "@errands")
    let membership = TagMembership(actionID: action.id, tagID: tag.id)
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
      try TagRecord.upsert { TagRecord(tag) }.execute(db)
      try TagMembershipRecord.upsert { TagMembershipRecord(membership) }.execute(db)
    }

    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [.success(PushResponse(accepted: [], rejected: [], cursor: .initial))],
        pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))]
      )
    } operation: {
      let model = AppModel()
      try await model.list.load()

      _ = await model.deleteContainer(.area(area.id))

      // The membership survives a bare delete fold by design (see
      // CascadeDelete's header) — it must be tombstoned by the spliced-in
      // ReferenceCascade cleanup, not left dangling off a tombstoned action.
      let membershipRow = try await database.read {
        try TagMembershipRecord.find(membership.id.rawValue).fetchOne($0)
      }
      #expect(membershipRow?.tombstoned == true)
      // The tag itself is untouched — only the membership row referencing the
      // deleted action is cleaned up.
      let tagRow = try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
      #expect(tagRow?.tombstoned == false)
    }
  }

  @Test(
    "a deleteContainer write failure surfaces via bannerMessage, returns false, leaves rows live"
  ) func deleteContainerWriteFailureSurfacesError() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

    struct SomeError: Error {}
    try await withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = AppModel()
      try await model.list.load()

      let deleted = await model.deleteContainer(.area(area.id))

      #expect(deleted == false)
      #expect(model.bannerMessage != nil)

      let areaRow = try await database.read { try AreaRecord.find(area.id.rawValue).fetchOne($0) }
      #expect(areaRow?.tombstoned == false)
    }
  }

  @Test("Dismiss clears a surfaced container-delete error — the banner has a way back down")
  func dismissBannerClearsContainerDeleteError() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

    struct SomeError: Error {}
    try await withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = AppModel()
      try await model.list.load()

      _ = await model.deleteContainer(.area(area.id))
      #expect(model.bannerMessage != nil)

      // The DO-19 gap this guards: `containerDeleteErrorMessage` rides
      // `bannerMessage`'s precedence chain, so the shared dismiss must clear
      // it too — not just the ListModel slots the shells used to clear inline.
      model.dismissBanner()
      #expect(model.containerDeleteErrorMessage == nil)
      #expect(model.bannerMessage == nil)
    }
  }

  @Test(
    "a delete failure while the auto-fading success notice is up surfaces the error, not the stale notice"
  ) func deleteFailureIsNotMaskedBySuccessSyncSummary() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

    struct SomeError: Error {}
    try await withDependencies {
      $0.syncEngine.sync = { SyncOutcome(accepted: 1, pulled: 0) }
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = AppModel()
      try await model.list.load()

      // A fresh success notice is showing (auto-dismiss armed but parked on
      // the suite's never-advanced TestClock), and it outranks the delete
      // error in `bannerMessage`'s precedence chain…
      await model.list.syncNow()
      #expect(model.list.syncSummary?.hasPrefix("Synced") == true)

      // …so a failing delete must clear that transient notice to surface its
      // own error (PRD §8.10: never silent), rather than letting the stale
      // "Synced —" text mask it until the fade timer got around to it.
      let deleted = await model.deleteContainer(.area(area.id))

      #expect(deleted == false)
      #expect(model.list.syncSummary == nil)
      #expect(model.containerDeleteErrorMessage != nil)
      #expect(model.bannerMessage == model.containerDeleteErrorMessage)
    }
  }

  @Test(
    "deleting the inspector's own selection force-closes the pane — the iOS sheet's only path back to closed"
  ) func deleteContainerOfSelectedNodeClosesInspector() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health")
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [.success(PushResponse(accepted: [], rejected: [], cursor: .initial))],
        pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))]
      )
    } operation: {
      let model = AppModel()
      try await model.list.load()
      try await model.sidebar.load()
      model.selectedContainerNode = .area(area.id)
      model.isInspectorPresented = true

      let deleted = await model.deleteContainer(.area(area.id))

      #expect(deleted == true)
      #expect(model.selectedContainerNode == nil)
      #expect(model.isInspectorPresented == false)
    }
  }

  @Test(
    "deleting an unrelated row never closes the inspector — neither over a live selection nor over an empty, manually-opened pane"
  ) func unrelatedDeleteLeavesInspectorOpen() async throws {
    @Dependency(\.defaultDatabase) var database
    let kept = Area(title: "Health")
    let unrelated = Area(title: "Chores")
    let alsoUnrelated = Area(title: "Errands")
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(kept) }.execute(db)
      try AreaRecord.upsert { AreaRecord(unrelated) }.execute(db)
      try AreaRecord.upsert { AreaRecord(alsoUnrelated) }.execute(db)
    }

    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [
          .success(PushResponse(accepted: [], rejected: [], cursor: .initial)),
          .success(PushResponse(accepted: [], rejected: [], cursor: .initial)),
        ],
        pullResponses: [
          .success(PullResponse(mutations: [], cursor: .initial)),
          .success(PullResponse(mutations: [], cursor: .initial)),
        ]
      )
    } operation: {
      let model = AppModel()
      try await model.list.load()
      try await model.sidebar.load()

      // A live selection survives an unrelated delete, and so does the pane.
      model.selectedContainerNode = .area(kept.id)
      model.isInspectorPresented = true
      _ = await model.deleteContainer(.area(unrelated.id))
      #expect(model.selectedContainerNode == .area(kept.id))
      #expect(model.isInspectorPresented == true)

      // A pane manually toggled open over NO selection also survives: this
      // delete cleared nothing, so the both-selections-nil state alone must
      // not trip the force-close.
      model.selectedContainerNode = nil
      #expect(model.isInspectorPresented == true)
      _ = await model.deleteContainer(.area(alsoUnrelated.id))
      #expect(model.isInspectorPresented == true)
    }
  }
}
