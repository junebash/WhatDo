// AppFeature
//
// The composition root (isowords `AppFeature` analogue): the one place that
// wires ``ListFeature``'s ``ListModel`` to the live ``DatabaseClient`` /
// ``ApiClient`` / ``SyncEngine`` stack, kept separate from the thin `WhatDo`
// app shell so the shell stays a one-file bootstrap. ``AppModel`` owns the
// app-lifecycle sync triggers (launch + foreground) that ``ListModel`` itself
// deliberately does not know about — it only exposes a manual `syncNow()`.
// Rejections surface through a non-blocking banner at the root, distinct from
// (and in addition to) the inline summary line ``ListFeature/ListView``
// renders for the last sync pass.

import ApiClient
import CaptureFeature
import DatabaseClient
import Dependencies
import Foundation
import InboxFeature
import ListFeature
import PlanningFeature
import ReviewFeature
import SQLiteData
import SeedDefaults
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine

// MARK: - Live graph bootstrap

extension DependencyValues {
  /// Install the live client stack this app runs on: the on-disk database,
  /// located in the DO-90 App Group container
  /// (``DatabaseClient/WhatDoDatabase/appGroupDatabasePath()``),
  /// plus an ``ApiClient`` pointed at `baseURL` — by default
  /// ``ApiClient/defaultBaseURL``, the same `127.0.0.1:8080` that `just
  /// run-server` binds. Call once, at the app entry point, via
  /// `prepareDependencies` — never in tests or previews, which install their
  /// own in-memory / mock stack instead.
  ///
  /// Passes `eraseDatabaseOnSchemaChangeInDebug: false` (DO-120): the
  /// App-Group container is the *one* on-disk store this bootstrap opens that
  /// isn't disposable — it's shared, unchanged, by every DEBUG build on the
  /// machine regardless of which git branch or worktree produced the binary.
  /// GRDB's DEBUG erase-on-schema-change convenience treats "this build
  /// doesn't recognize a migration the store has already applied" as license
  /// to `db.erase()` the whole store before re-running migrations from
  /// scratch. That's exactly what happens the moment any other branch's DEBUG
  /// build (this repo runs several in parallel worktrees) has advanced the
  /// shared store past what a since-checked-out or stale branch's migrator
  /// knows about — a routine `tuist build && run` from a different worktree
  /// silently destroyed the real data. With erase off, that same divergence
  /// instead falls through to GRDB's normal migration application: forward
  /// migrations the store hasn't seen yet still apply cleanly (the common
  /// case — an ordinary `main` build after a schema-adding merge), and a
  /// build that's behind the store's already-applied set is left as a no-op
  /// rather than a wipe. The one capability this trades away: editing the SQL
  /// *inside* an already-applied migration no longer self-heals via erase —
  /// its identifier is already recorded as applied, so the edit is silently
  /// ignored against the shared store. That's an acceptable, narrow cost
  /// (reset a throwaway local store to iterate on unshipped migration SQL)
  /// against "never destroy June's real data by accident."
  ///
  /// On iOS, also applies the DO-100 spike's Data Protection policy
  /// (``DatabaseClient/WhatDoDatabase/protectAppGroupStore(at:)``) to the
  /// just-opened store right after the migrator runs — this is the one choke
  /// point every process that opens the App-Group store passes through
  /// today (the macOS and iOS apps) and will pass through tomorrow (a P15
  /// Share Extension, per DO-13), so landing the policy here rather than at
  /// some one-time "install" moment keeps it correct regardless of which
  /// process bootstraps the store first. A no-op on macOS, which has no
  /// per-file Data Protection classes to set.
  public mutating func bootstrapLiveApp(baseURL: URL = ApiClient.defaultBaseURL) throws {
    installLiveApp(database: try WhatDoDatabase.openAppGroupStore(), baseURL: baseURL)
  }

  /// Install an already-resolved database as the live app stack — the DO-117
  /// counterpart to ``bootstrapLiveApp(baseURL:)``, split out so the potentially
  /// stalling open+migrate (``DatabaseClient/WhatDoDatabase/openAppGroupStore()``)
  /// can run off the main thread first and be installed here only once it
  /// resolves. This is where the load-bearing ordering invariant is honored:
  /// `defaultDatabase`/`apiClient` are set here, and nothing that reads them —
  /// most importantly ``AppModel`` and its ``ListFeature/ListModel`` `@FetchAll`
  /// graph — may be constructed until after this runs (see ``AppBootstrapModel``).
  public mutating func installLiveApp(
    database: any DatabaseWriter,
    baseURL: URL = ApiClient.defaultBaseURL
  ) {
    defaultDatabase = database
    apiClient = .live(baseURL: baseURL)
  }

  /// Install the DO-117 degraded fallback stack, used when the live App-Group
  /// store can't be opened within the launch timeout: an ephemeral throwaway
  /// store plus an offline ``ApiClient``.
  ///
  /// The store is a unique temp file, opened locally so it can never re-trigger
  /// the App-Group container provisioning stall this fallback exists to survive.
  /// The user can look around, but writes land only in this throwaway store and
  /// are lost on relaunch — ``AppModel/persistenceWarning`` says so plainly. The
  /// ``ApiClient`` is an empty mock, which throws `.transport` on every push and
  /// pull (harmlessly swallowed by ``ListFeature/ListModel`` sync), so nothing
  /// from the throwaway store is ever pushed to the server. Best-effort: if even
  /// the temp store fails to open there is nothing better to fall back to, so it
  /// swallows rather than throws — the banner still renders regardless.
  public mutating func installInMemoryFallback() {
    let path = "\(NSTemporaryDirectory())\(UUID().uuidString).db"
    try? bootstrapDatabase(path: path)
    apiClient = .mock()
  }
}

// MARK: - Model

/// The composition root's observable model: holds the ``ListModel`` and
/// ``SidebarModel``, plus the shell-level UI state (selected nav destination,
/// inspector visibility) that governs the three-region window but that no
/// individual feature model knows about — drives the sync triggers a
/// standalone list doesn't own — sync once on launch, and again every time the
/// app returns to the foreground.
@MainActor @Observable public final class AppModel {
  /// The engage list, composed from the live (or test/preview-overridden)
  /// dependency stack.
  public let list: ListModel

  /// The Areas + Projects tree feeding the sidebar, composed from the same
  /// dependency stack as ``list``.
  public let sidebar: SidebarModel

  /// The Inbox surface: every live Triage action (DO-29). Composed from the
  /// same dependency stack as ``list``/``sidebar``.
  public let inbox: InboxModel

  /// The Planning outline (DO-36): the containment tree of Areas → Projects →
  /// Actions, showing the deferred/blocked/on-hold structure Engage hides.
  /// Composed from the same dependency stack as ``list``/``sidebar``/``inbox``;
  /// it reuses the shell's existing inspector selection (``selectedActionID``/
  /// ``selectedContainerNode``) rather than owning any of its own, so a row tap
  /// opens the same inspector Engage and the sidebar already drive.
  public let planning: PlanningModel

  /// The Review surfaces (DO-25/DO-26, PRD §8.8): the passive needs-review list
  /// and its unobtrusive badge count, plus the step-through review session.
  /// Composed from the same dependency stack as the other surfaces; contributes
  /// no urgency and is never pushed — a tool the user picks up.
  public let review: ReviewModel

  /// The DO-20 tag-vocabulary management surface, hosted at
  /// ``SidebarDestination/tags``. Composed from the same dependency stack as
  /// ``list``/``sidebar``/``inbox``; unlike ``actionFields``/
  /// ``containerDetail`` it has no per-selection reset, since every row it
  /// shows is independently live-edited rather than tracking one "current
  /// selection."
  public let tagManagement: TagManagementModel

  /// The DO-21 Settings surface model, hosted at both
  /// ``SidebarDestination/settings`` and the macOS ``Settings`` scene (⌘,,
  /// wired in `App/Sources/WhatDoApp.swift`) — one instance so a knob tuned
  /// through either host is immediately visible in the other. Composed from
  /// the same dependency stack as ``list``/``sidebar``/``inbox``/
  /// ``tagManagement``; no per-selection reset, mirroring ``tagManagement``'s
  /// rationale exactly.
  public let settings: SettingsModel

  /// The DO-24 local-notification scheduling loop. Composed from the same
  /// dependency stack as every other model here, but — unlike them — inert
  /// until ``startNotificationScheduling()`` runs; see
  /// ``NotificationReschedulerModel/start()``'s doc for why that call is kept
  /// out of this initializer.
  public let notifications: NotificationReschedulerModel

  /// Which top-level nav destination is showing in the content region. Every
  /// destination now hosts real content: ``SidebarDestination/engage``,
  /// ``SidebarDestination/inbox``, ``SidebarDestination/planning`` (DO-36),
  /// ``SidebarDestination/review`` (DO-25/DO-26), ``SidebarDestination/tags``,
  /// and ``SidebarDestination/settings``.
  public var selectedView: SidebarDestination = .engage

  /// Whether the inspector pane is open, toggled by the toolbar's (i) button
  /// or auto-opened by a fresh selection (see ``selectedActionID``'s `didSet`).
  public var isInspectorPresented: Bool = false

  /// The id of the action currently shown/edited in the inspector pane
  /// (DO-94). Keyed by id, not a cached snapshot — ``selectedAction`` re-
  /// resolves it fresh from ``list`` on every read, so a concurrent write (a
  /// field edit landing, a sync pull, a rollback) can never leave this pointing
  /// at stale data. `AppModel` is the one place Engage, Inbox, and (P13)
  /// Planning all already compose, so it is the natural host for state all
  /// three surfaces — and P10's ledger — must read (design doc §2.1).
  public var selectedActionID: SharedUtilities.EntityID<Action>? {
    didSet {
      guard selectedActionID != oldValue else { return }
      // Open the pane on select so the panel is actually visible (the (i)
      // toggle is the manual open/close; a selection auto-reveals). Never
      // force-close on deselect — the user may want the pane to stay open.
      if selectedActionID != nil {
        isInspectorPresented = true
        // DO-22: an action selection and a container selection are mutually
        // exclusive inspector content (``InspectorView`` shows at most one).
        // Routes through this same property's own didSet below, which is a
        // structural no-op when it's already nil (the `oldValue != new` guard
        // there breaks what would otherwise be a two-property setter cycle).
        selectedContainerNode = nil
      }
      actionFields.reset(currentParent: selectedAction?.parent)
    }
  }

  /// The live snapshot of ``selectedActionID``, re-resolved from
  /// ``list``'s reactive ``ListFeature/ListModel/actionRecords`` on every
  /// read — never a cache. `list.actionRecords` is every live action
  /// (Triage included), a superset of Inbox's Triage-only set, so a Triage
  /// action selected from Inbox still resolves here. Naturally `nil` once the
  /// row tombstones or drops out of ``ListFeature/ListModel/actionRecords``
  /// — no explicit invalidation needed.
  public var selectedAction: Action? {
    guard let selectedActionID else { return nil }
    return list.actionRecords.first { $0.id == selectedActionID.rawValue }?.action
  }

  /// The id of the container (Area or Project) currently shown/edited in the
  /// inspector pane (DO-22) — the sidebar-tap analogue of ``selectedActionID``.
  /// Mutually exclusive with it (see that property's didSet): selecting a
  /// container clears any selected action, so ``InspectorView`` never has to
  /// arbitrate between two live selections.
  public var selectedContainerNode: SharedMutations.ContainerNode? {
    didSet {
      guard selectedContainerNode != oldValue else { return }
      if selectedContainerNode != nil {
        isInspectorPresented = true
        selectedActionID = nil
      }
      containerDetail.reset(for: selectedContainer)
    }
  }

  /// Handle the iOS inspector being dismissed by the user — a swipe-down at
  /// compact width (iPhone, iPad Slide Over) or the collapse control on
  /// regular-width iPad, both of which write `isInspectorPresented = false`
  /// straight through the `.inspector` binding. Clears whichever selection was
  /// driving the pane so re-tapping the SAME row re-enters
  /// ``selectedActionID``/``selectedContainerNode``'s `didSet`: their
  /// `!= oldValue` guard would otherwise make the re-tap a silent no-op, leaving
  /// the inspector shut with no way to reopen it short of selecting a different
  /// row first. macOS keeps its selection when its explicit (i) toggle closes
  /// the inspector as a column, so `AppView` never routes through here — only
  /// ``AppTabView``'s `.onChange(of: isInspectorPresented)` does.
  public func inspectorWasDismissed() {
    isInspectorPresented = false
    selectedActionID = nil
    selectedContainerNode = nil
  }

  /// The live snapshot of ``selectedContainerNode``, re-resolved from
  /// ``sidebar``'s reactive ``SidebarModel/areaRecords``/
  /// ``SidebarModel/projectRecords`` on every read — never a cache, mirroring
  /// ``selectedAction``'s rationale exactly (a concurrent rename/status write/
  /// sync pull must never leave this pointing at stale data).
  public var selectedContainer: ContainerDetailTarget? {
    guard let selectedContainerNode else { return nil }
    switch selectedContainerNode {
    case .project(let id):
      return sidebar.projectRecords.first { $0.id == id.rawValue }.map { .project($0.project) }
    case .area(let id):
      return sidebar.areaRecords.first { $0.id == id.rawValue }.map { .area($0.area) }
    }
  }

  /// The direct-child counts DO-22's browsing requirement asks the inspector
  /// to show for ``selectedContainer`` — `nil` when nothing is selected.
  /// Computed off ``sidebar``'s already-fetched area/project arrays and
  /// ``list``'s already-fetched action array (see ``ContainerChildCounts``'s
  /// doc for why this is a fresh derivation rather than a query
  /// ``SidebarModel`` itself would carry per row).
  public var selectedContainerChildCounts: ContainerChildCounts? {
    guard let node = selectedContainerNode else { return nil }
    let areaCount: Int
    if case .area(let id) = node {
      areaCount = sidebar.areaRecords.filter { $0.parent == id.rawValue }.count
    } else {
      // A project can never parent an area (PRD §8.1) — no query needed.
      areaCount = 0
    }
    let projectParent: ProjectParent
    let actionParent: ActionParent
    switch node {
    case .project(let id):
      projectParent = .project(id)
      actionParent = .project(id)
    case .area(let id):
      projectParent = .area(id)
      actionParent = .area(id)
    }
    let projectCount = sidebar.projectRecords.filter { $0.parent == projectParent }.count
    let actionCount = list.actionRecords.filter { $0.parent == actionParent }.count
    return ContainerChildCounts(areas: areaCount, projects: projectCount, actions: actionCount)
  }

  /// The long-lived DO-22 container-detail model for ``selectedContainer`` —
  /// the container analogue of ``actionFields``. One instance for the app's
  /// lifetime; its transient UI state is reset by ``selectedContainerNode``'s
  /// didSet.
  public let containerDetail: ContainerDetailModel

  /// The long-lived DO-94 inline fields model for ``selectedAction``. One
  /// instance for the app's lifetime (unlike ``capture``/``clarify``/
  /// ``containerCreate``, which are minted fresh per presentation) — it writes
  /// every field immediately, so there is no draft to leak between selections;
  /// its transient UI state is reset by ``selectedActionID``'s `didSet`.
  public let actionFields: ActionFieldsModel

  /// The one modal sheet currently presented over the app shell, or `nil` when
  /// none is. Capture (PRD §8.7, DO-32), clarify (DO-28), and container-create
  /// (DO-93) are mutually exclusive — the window hosts one sheet at a time — so
  /// they share a single enum driving a single ``.sheet(item:)`` at the
  /// ``AppView`` root, rather than three optional properties fanned across three
  /// view nodes. That earlier trio raced: SwiftUI reliably drives only one sheet
  /// per view hierarchy, and capture's (the outermost, stacked past `.overlay`)
  /// silently lost, so its button did nothing. Each case is minted fresh on
  /// present so a stale draft/selection never leaks into the next presentation.
  public var destination: Destination?

  /// The mutually-exclusive modal sheets the shell can present. One enum, one
  /// ``.sheet(item:)`` — see ``destination``.
  public enum Destination: Identifiable {
    case capture(CaptureModel)
    case clarify(ClarifyModel)
    case containerCreate(ContainerCreateModel)

    /// Keys the ``.sheet(item:)`` off the presented model's stable per-instance
    /// id, so a fresh present (new model, new id) re-presents the sheet.
    public var id: UUID {
      switch self {
      case .capture(let model): return model.id
      case .clarify(let model): return model.id
      case .containerCreate(let model): return model.id
      }
    }
  }

  /// The presented capture draft, if ``destination`` is currently a capture — a
  /// typed convenience for the commit path (and tests) that only care about the
  /// capture case. Get-only: presenting/dismissing goes through ``destination``.
  public var capture: CaptureModel? {
    if case .capture(let model) = destination { return model } else { return nil }
  }

  /// The presented clarify session, if ``destination`` is currently a clarify.
  public var clarify: ClarifyModel? {
    if case .clarify(let model) = destination { return model } else { return nil }
  }

  /// The presented container-create draft, if ``destination`` is currently one.
  public var containerCreate: ContainerCreateModel? {
    if case .containerCreate(let model) = destination { return model } else { return nil }
  }

  /// This app's one `GlobalHotKeyCenter`, or `nil` until `startGlobalHotKey()`
  /// runs (DO-30). `@ObservationIgnored`: not UI-observable state.
  ///
  /// **`internal`, not `private`, on purpose.** Its accessors
  /// (`startGlobalHotKey()` / `summonCapture()`) live in `extension AppModel` in
  /// the separate `GlobalHotKey.swift` — deliberately, to keep `import AppKit`
  /// out of this composition-root file. Swift's `private` is file-scoped even
  /// for extensions of the same type, so `private` here would make those
  /// accessors fail to compile. `internal` still keeps it out of `AppModel`'s
  /// public API; the only public consumer (`WhatDoApp`) touches only
  /// `startGlobalHotKey()`.
  // DO-16: macOS-only, matching `GlobalHotKey.swift`'s own `#if os(macOS)` —
  // see that file's header for why the concept doesn't exist on iOS.
  #if os(macOS)
    @ObservationIgnored var hotKeyCenter: GlobalHotKeyCenter?
  #endif

  /// Non-`nil` when the app launched into the DO-117 in-memory fallback because
  /// the on-disk App-Group store could not be opened within the launch timeout
  /// (the transient first-launch container-provisioning stall). It is both the
  /// persistent banner text — surfaced with precedence over any sync notice in
  /// ``bannerMessage`` — and the flag that suppresses launch sync/seed
  /// (``syncThenSeedOnActivate()``), since a throwaway store must never be
  /// pushed to the server or seeded. Set once at construction by
  /// ``AppBootstrapModel`` and never changed; the condition is only cleared by
  /// relaunching.
  public let persistenceWarning: String?

  /// The last ``deleteContainer(_:)`` write failure, folded into
  /// ``bannerMessage`` (PRD §8.10: never silent) rather than given its own
  /// UI — the operation is triggered from two surfaces (the inspector, the
  /// sidebar context menu), so one shared banner beats forking the error
  /// display per call site.
  public var containerDeleteErrorMessage: String?

  /// The root banner's message. The DO-117 ``persistenceWarning`` takes
  /// precedence when set (it is a persistent, launch-level condition), otherwise
  /// the last sync pass's non-blocking summary, then the last local write
  /// failure, then the last DO-19 container-delete failure, mirrored from
  /// ``list`` (PRD §8.10: a reject is surfaced, never silent, but also never
  /// blocks the user). The transient kinds share one banner slot; only the
  /// persistent DO-106 sidebar indicator needs to (and, per DO-111, now does)
  /// tell them apart.
  public var bannerMessage: String? {
    persistenceWarning ?? list.syncSummary ?? list.lastWriteErrorMessage
      ?? containerDeleteErrorMessage
  }

  /// The root banner's "Dismiss" action: clears every *transient* slot
  /// ``bannerMessage`` reads — never ``persistenceWarning``, which is
  /// permanent by design (a `let`, with no clear path at all; see its own
  /// doc) and stays undismissable regardless of this call. One shared method
  /// (rather than each shell inlining its own partial clear) so a slot added
  /// to ``bannerMessage`` in the future can't again ride along dismissible
  /// in precedence but silently NOT get cleared by "Dismiss" — the DO-19 gap
  /// this closes: `containerDeleteErrorMessage` used to be left out of both
  /// shells' inline dismiss handlers, so tapping Dismiss while a delete error
  /// was showing silently did nothing.
  public func dismissBanner() {
    list.lastWriteErrorMessage = nil
    list.dismissSyncSummary()
    containerDeleteErrorMessage = nil
  }

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init(
    list: ListModel = ListModel(),
    sidebar: SidebarModel = SidebarModel(),
    inbox: InboxModel = InboxModel(),
    planning: PlanningModel = PlanningModel(),
    review: ReviewModel = ReviewModel(),
    actionFields: ActionFieldsModel = ActionFieldsModel(),
    containerDetail: ContainerDetailModel = ContainerDetailModel(),
    tagManagement: TagManagementModel = TagManagementModel(),
    settings: SettingsModel = SettingsModel(),
    notifications: NotificationReschedulerModel = NotificationReschedulerModel(),
    persistenceWarning: String? = nil
  ) {
    self.list = list
    self.sidebar = sidebar
    self.inbox = inbox
    self.planning = planning
    self.review = review
    self.actionFields = actionFields
    self.containerDetail = containerDetail
    self.tagManagement = tagManagement
    self.settings = settings
    self.notifications = notifications
    self.persistenceWarning = persistenceWarning
  }

  /// Start the DO-24 notification-scheduling loop — see
  /// ``NotificationReschedulerModel/start()``'s doc for the full contract.
  /// Called once by each platform shell (`WhatDoApp.init()`, both macOS and
  /// iOS), the cross-platform analogue of macOS-only ``startGlobalHotKey()``.
  public func startNotificationScheduling() { notifications.start() }

  /// The shell's current inspector selection projected onto Planning's node
  /// identity, for row highlighting — the read-side counterpart to
  /// ``selectPlanningNode(_:)``. Resolves whichever of the two mutually-
  /// exclusive selections (action or container) is live; a selected action that
  /// isn't in the Planning tree (a Triage item selected from Inbox) simply
  /// highlights nothing here, which is correct.
  public var planningSelection: PlanningNodeID? {
    if let selectedActionID { return .action(selectedActionID) }
    switch selectedContainerNode {
    case .area(let id): return .area(id)
    case .project(let id): return .project(id)
    case nil: return nil
    }
  }

  /// Route a Planning row tap to the shell's existing inspector selection: a
  /// container node selects the container, an action node selects the action.
  /// Both properties already own the mutual-exclusion and inspector-reveal
  /// behavior (see their `didSet`s), so Planning adds no selection concept of
  /// its own — it just names which existing target a row points at.
  public func selectPlanningNode(_ id: PlanningNodeID) {
    switch id {
    case .area(let areaID): selectedContainerNode = .area(areaID)
    case .project(let projectID): selectedContainerNode = .project(projectID)
    case .action(let actionID): selectedActionID = actionID
    }
  }

  /// Run one sync pass. Called on launch and whenever the app returns to the
  /// foreground; never throws to the caller — a transport failure becomes part
  /// of the banner message, same as a per-mutation reject.
  public func syncOnActivate() async { await list.syncNow() }

  /// Seed the shipped-default entities (DO-114: the Today preset, the default
  /// energy-option set) if this store hasn't seen them yet — see
  /// ``SeedDefaults/seedIfNeeded()`` for the idempotency contract. `try?` for
  /// the same reason ``syncOnActivate()`` never throws to its caller: seeding
  /// is idempotent, so a transient local-store failure here just retries
  /// harmlessly on the next call.
  ///
  /// **Not a standalone call site.** Nothing calls this directly except
  /// ``syncThenSeedOnActivate()`` below — kept `public` only so it stays
  /// independently unit-testable, not as an invitation to call it out of
  /// order. See that method's doc for why the sync-then-seed order is kept as
  /// defense-in-depth (the create-fold, not the order, is what now guarantees
  /// correctness).
  public func seedDefaultsIfNeeded() { try? SeedDefaults.seedIfNeeded() }

  /// Run one sync pass, then seed — in that order, always together. This is
  /// the one call site ``AppView``'s launch `.task` and foreground
  /// `onChange(of: scenePhase)` both use, so the ordering lives in exactly one
  /// place instead of being copy-pasted (and potentially drifted) across both.
  ///
  /// **The order is defense-in-depth, no longer load-bearing (DO-114).** Sync
  /// first means the local "have I already got this id" check that guards
  /// seeding usually sees the account's real Today (pulled a moment earlier)
  /// and skips re-seeding entirely — so in the common online case no duplicate
  /// default create is ever minted. But that ordering is now a latency
  /// optimization, not the correctness boundary: even when it is *defeated* —
  /// a first launch that is fully offline, so ``syncOnActivate()`` pulls
  /// nothing and seeding queues a default `create(Today)` into the outbox —
  /// the create-fold itself is safe. Every fold now applies a create at an
  /// already-live keyed id as a **no-op** (first-create-wins; see
  /// ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)``), so
  /// when that offline default later syncs into an account whose seeded Today
  /// was renamed, it folds away without touching the rename. The account's
  /// real preset can no longer be clobbered whichever order these two run in.
  /// See ``AppFeatureTests`` for both the online-skip and offline-still-seeds
  /// regression tests.
  public func syncThenSeedOnActivate() async {
    // DO-117: in the in-memory degraded fallback the store is a throwaway that
    // must never reach the server or be seeded — the writes wouldn't survive
    // relaunch anyway. Skip both; the persistent banner already tells the user.
    guard persistenceWarning == nil else { return }
    await syncOnActivate()
    seedDefaultsIfNeeded()
  }

  /// Open the DO-28 clarify session for `action` — the
  /// ``InboxFeature/InboxView`` `onClarify` target. A no-op while any sheet is
  /// already up (``destination`` non-nil): the window hosts one sheet at a time,
  /// so staging a clarify over an open one would silently replace it — see
  /// ``presentCapture()``'s and ``presentContainerCreate(_:)``'s matching guards.
  public func beginClarify(_ action: Action) {
    guard destination == nil else { return }
    destination = .clarify(ClarifyModel(action: action))
  }

  /// Dismiss the clarify sheet without writing anything.
  public func cancelClarify() { if case .clarify = destination { destination = nil } }

  /// Commit the clarify decision: write it, and on success dismiss the sheet
  /// and nudge a sync (best-effort, same rationale as ``commitCapture()``). One
  /// `commit()` covers both plain-clarify and convert-to-project — the model
  /// branches internally on ``ClarifyModel/convertToProject`` — so this needs
  /// only one intent. The `guard let clarify, clarify.commit()` also makes a
  /// stray double-commit a structural no-op, exactly like ``commitCapture()``.
  public func commitClarify() async {
    guard let clarify, clarify.commit() else { return }
    destination = nil
    await list.syncNow()
  }

  /// Open the quick-capture sheet (PRD §8.7) with a blank draft. The single
  /// entry point ⌘N, the sidebar's Capture button, the app-chrome toolbar
  /// button (DO-31), and DO-30's global shortcut (via ``summonCapture()``)
  /// all call. A no-op while any sheet is already up (``destination`` non-nil):
  /// the ⌘N menu command stays enabled behind the window-modal sheet on macOS,
  /// and re-minting the model would swap the sheet out under the user and
  /// silently drop whatever they had typed — clarify and container-create are
  /// guarded the same way, since the window hosts one sheet at a time.
  public func presentCapture() {
    guard destination == nil else { return }
    destination = .capture(CaptureModel())
  }

  /// Dismiss the sheet without capturing.
  public func cancelCapture() { if case .capture = destination { destination = nil } }

  /// Commit the draft: write it, and on success dismiss the sheet and nudge a
  /// sync so it reaches the server promptly. The nudge is best-effort, not a
  /// correctness requirement — the write is durable in the local store the
  /// instant it returns, and the next launch/foreground ``syncOnActivate()``
  /// would push it regardless. On failure the sheet stays open with
  /// ``CaptureFeature/CaptureModel/errorMessage`` set so the user can retry
  /// without losing the draft. The `guard let capture` also makes a stray
  /// double-commit (Return firing both `.onSubmit` and the default-action
  /// button) a structural no-op: the first commit nils `capture` before any
  /// suspension, so the second's guard fails.
  public func commitCapture() async {
    guard let capture, capture.capture() else { return }
    destination = nil
    await list.syncNow()
  }

  /// Open the "New Area"/"New Project" sheet (DO-93) for `kind`. The
  /// sidebar's "+" menu is today's one call site; DO-28's clarify flow
  /// reuses ``ContainerCreateModel``/``ContainerCreateForm`` directly rather
  /// than this entry point (it embeds the form in its own sheet). A no-op
  /// while any sheet is up, mirroring ``presentCapture()``'s guard — the window
  /// can host only one `.sheet` at a time.
  public func presentContainerCreate(_ kind: ContainerCreateModel.Kind) {
    guard destination == nil else { return }
    destination = .containerCreate(ContainerCreateModel(kind: kind))
  }

  /// Dismiss the sheet without creating anything.
  public func cancelContainerCreate() {
    if case .containerCreate = destination { destination = nil }
  }

  /// Commit the draft: write it, dismiss on success, and nudge a sync
  /// (best-effort, same rationale as ``commitCapture()``). On a blank title or
  /// write failure this is a no-op and the sheet stays open with
  /// ``ContainerCreateModel/errorMessage`` set for a retry. The `guard let`
  /// also makes a stray double-submit a structural no-op: the first call nils
  /// `containerCreate` before any suspension, so the second's guard fails.
  ///
  /// The created container's identity is intentionally discarded here — the
  /// sidebar's standalone "+" has no action in context to file anywhere.
  /// DO-28's clarify session drives its own ``ContainerCreateModel`` and
  /// consumes `create()`'s returned ``SharedModels/ActionParent`` to file the
  /// item it is clarifying, in the same gesture. That reuse is why `create()`
  /// returns the parent instead of `Void`; this call site just doesn't need
  /// it.
  public func commitContainerCreate() async {
    guard let containerCreate, containerCreate.create() != nil else { return }
    destination = nil
    await list.syncNow()
  }

  // MARK: - DO-19: container cascade delete

  /// A throwaway ``SharedMutations/WorldState`` snapshot assembled from
  /// ``list``'s own live tables. ``ListFeature/ListModel`` already fetches
  /// every table ``SharedMutations/CascadeDelete`` needs — actions, projects,
  /// and areas for the containment walk, plus tag memberships and
  /// blocks/relates-to links for the ``SharedMutations/ReferenceCascade``
  /// cleanup it splices in per descendant — so this reads one already-
  /// fetched, internally consistent set rather than mixing ``list``'s copy of
  /// the containment tables with ``sidebar``'s.
  private var cascadeWorldState: WorldState {
    var state = WorldState()
    state.areas = Dictionary(
      list.areaRecords.lazy.map { (SharedUtilities.EntityID<Area>(rawValue: $0.id), $0.area) },
      uniquingKeysWith: { first, _ in first }
    )
    state.projects = Dictionary(
      list.projectRecords.lazy.map {
        (SharedUtilities.EntityID<Project>(rawValue: $0.id), $0.project)
      },
      uniquingKeysWith: { first, _ in first }
    )
    state.actions = Dictionary(
      list.actionRecords.lazy.map {
        (SharedUtilities.EntityID<Action>(rawValue: $0.id), $0.action)
      },
      uniquingKeysWith: { first, _ in first }
    )
    state.tagMemberships = Dictionary(
      list.tagMembershipRecords.lazy.map { ($0.membership.id, $0.membership) },
      uniquingKeysWith: { first, _ in first }
    )
    state.blocksLinks = Dictionary(
      list.blocksLinkRecords.lazy.map { ($0.link.id, $0.link) },
      uniquingKeysWith: { first, _ in first }
    )
    state.relatesToLinks = Dictionary(
      list.relatesToLinkRecords.lazy.map { ($0.link.id, $0.link) },
      uniquingKeysWith: { first, _ in first }
    )
    return state
  }

  /// The live descendant count DO-19's confirmation dialog names ("This
  /// deletes X and its N descendants") — computed against the same
  /// ``cascadeWorldState`` snapshot ``deleteContainer(_:)`` itself walks, so
  /// the number shown is never a guess: it is exactly what a confirmed
  /// delete is about to tombstone.
  public func liveDescendantCount(of node: SharedMutations.ContainerNode) -> Int {
    cascadeWorldState.liveDescendants(of: node).count
  }

  /// DO-19: cascade-delete `node` and every live descendant (PRD §8.10 —
  /// "cascade is the only delete"), the confirmed action behind the
  /// count-naming dialog ``liveDescendantCount(of:)`` feeds. Mints the whole
  /// ``SharedMutations/CascadeDelete`` batch — a per-descendant tombstone,
  /// each preceded by its own ``SharedMutations/ReferenceCascade`` reference
  /// cleanup, target tombstoned last — against one ``cascadeWorldState``
  /// snapshot, and writes every mutation through the same optimistic
  /// per-mutation path the rest of the app uses. A failure mid-batch stops
  /// and surfaces via ``containerDeleteErrorMessage`` (PRD §8.10: never
  /// silent); the remaining rows simply stay live, retryable.
  ///
  /// Deliberately carries no terminal-status precondition: DO-19 diverges
  /// from the resolve-first rule ``SharedMutations/MutationValidation``
  /// enforces for terminal *transitions* — deleting isn't a claim about
  /// reality, so a non-terminal descendant never blocks it.
  ///
  /// On success, clears whichever of ``selectedContainerNode``/
  /// ``selectedActionID`` pointed into the just-deleted subtree — `node`
  /// itself, a descendant project/area, or a descendant action — so the
  /// inspector never keeps showing a tombstoned row. Then nudges an explicit
  /// sync, mirroring ``commitCapture()``/``commitClarify()``/
  /// ``commitContainerCreate()``: this write goes through ``syncEngine``
  /// directly rather than ``list``'s own debounced-auto-sync `write(_:)`, so
  /// nothing else arms that debounce for it.
  @discardableResult public func deleteContainer(
    _ node: SharedMutations.ContainerNode
  ) async -> Bool {
    let state = cascadeWorldState
    let descendants = state.liveDescendants(of: node)
    for mutation in CascadeDelete.mutations(deleting: node, in: state) {
      do { try syncEngine.write(mutation) } catch {
        containerDeleteErrorMessage = error.localizedDescription
        // A prior successful sync can leave `list.syncSummary` set to an
        // auto-dismissing "Synced — …" notice, which `bannerMessage` reads
        // ahead of `containerDeleteErrorMessage` — so without this, a delete
        // that fails mid-batch could surface no error at all until that
        // notice's own timer fades it (PRD §8.10: never silent). A genuine
        // unresolved sync failure (not auto-dismissing) is left in place —
        // see ``ListFeature/ListModel/clearAutoDismissingSyncSummary()``.
        list.clearAutoDismissingSyncSummary()
        return false
      }
    }
    containerDeleteErrorMessage = nil
    // Mirrors ``ListFeature/ListModel/write(_:)``'s own success behavior: a
    // stale write failure from before this delete must not go on outranking
    // this call's own (successful) outcome in `bannerMessage`.
    list.lastWriteErrorMessage = nil
    clearSelection(afterDeleting: node, descendants: descendants)
    await list.syncNow()
    return true
  }

  /// Clears ``selectedContainerNode``/``selectedActionID`` if either pointed
  /// into the subtree ``deleteContainer(_:)`` just tombstoned — and, only
  /// when that clears BOTH selections, force-closes the inspector.
  ///
  /// That force-close is the deliberate exception to
  /// ``selectedContainerNode``/``selectedActionID``'s own didSets, which
  /// intentionally never force-close on a plain deselect (the user may want
  /// the pane to stay open). On macOS the inspector is a column, so an empty
  /// pane is harmless either way. On iOS it's a modal `.inspector` sheet
  /// (`AppTabView.swift`), so leaving it open after its own selection was
  /// just deleted would strand the user staring at a "Nothing selected"
  /// sheet with no obvious connection to the delete they just confirmed —
  /// `isInspectorPresented` otherwise has no other path back to `false` here.
  /// Guarded on THIS call having cleared something AND both selections ending
  /// nil, so deleting an unrelated row from the sidebar never closes a pane
  /// the user is actively looking at — whether it's showing a live selection
  /// (the selection survives, so the second conjunct fails) or was manually
  /// toggled open over no selection at all (nothing was cleared, so the
  /// first conjunct fails; without it, both-nil alone would fire here).
  private func clearSelection(
    afterDeleting node: SharedMutations.ContainerNode,
    descendants: [ContainmentDescendant]
  ) {
    var clearedSelection = false
    if let selectedContainerNode,
      selectedContainerNode == node
        || descendants.contains(where: { $0.containerNode == selectedContainerNode })
    {
      self.selectedContainerNode = nil
      clearedSelection = true
    }
    if let selectedActionID,
      descendants.contains(where: {
        if case .action(let id, _) = $0 { return id == selectedActionID }
        return false
      })
    {
      self.selectedActionID = nil
      clearedSelection = true
    }
    if clearedSelection && selectedContainerNode == nil && selectedActionID == nil {
      isInspectorPresented = false
    }
  }
}

extension ContainmentDescendant {
  /// This descendant's identity as a ``SharedMutations/ContainerNode``, or
  /// `nil` for an `.action` (never a container) — the projection
  /// ``AppModel``'s cascade-delete selection-clearing needs to compare a
  /// descendant against ``AppModel/selectedContainerNode`` without
  /// re-deriving the case split inline.
  fileprivate var containerNode: SharedMutations.ContainerNode? {
    switch self {
    case .project(let id, _): return .project(id)
    case .area(let id, _): return .area(id)
    case .action: return nil
    }
  }
}

// MARK: - View

/// The app's root view: the three-region window shell (sidebar / content /
/// inspector) plus a dismissible, non-blocking banner for the last sync
/// pass's outcome. `NavigationSplitView` + `.inspector()` are Apple's own
/// sidebar/content/inspector idiom, so the sidebar-collapse toolbar control,
/// the inspector's open/close animation, and fixed-width column pinning all
/// come from the platform rather than being hand-rolled.
public struct AppView: View {
  @State private var model: AppModel
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @Environment(\.scenePhase) private var scenePhase

  public init(model: AppModel = AppModel()) { _model = State(wrappedValue: model) }

  public var body: some View {
    NavigationSplitView(columnVisibility: $columnVisibility) {
      SidebarView(
        selectedView: $model.selectedView,
        sidebar: model.sidebar,
        list: model.list,
        reviewDueCount: model.review.dueCount,
        selectedContainerNode: model.selectedContainerNode,
        onCapture: model.presentCapture,
        onCreateContainer: model.presentContainerCreate,
        onSelectContainer: { model.selectedContainerNode = $0 },
        descendantCount: model.liveDescendantCount,
        onDeleteContainer: { node in Task { await model.deleteContainer(node) } }
      ).navigationSplitViewColumnWidth(248)
    } detail: {
      content.toolbar {
        // DO-31: the app-chrome capture affordance (PRD §8.7). Attached to
        // `content` — outside the `selectedView` switch — so it renders on
        // every top-level surface (engage/planning/inbox/review) through one
        // declaration, and, because SwiftUI toolbars *compose* rather than
        // replace, it survives as Planning/Review later add their own
        // screen-level toolbars. Deliberately carries NO `.keyboardShortcut`:
        // ⌘N is already owned by `WhatDoApp`'s `CommandGroup(replacing:
        // .newItem)`, and a second registration of the same chord would be a
        // duplicate/ambiguous binding — the shortcut is surfaced only in
        // `.help`. Re-entry is a no-op inside `presentCapture()`, so the
        // button needs no `.disabled` gate.
        ToolbarItem(placement: .navigation) {
          Button(action: model.presentCapture) {
            Label("Capture", systemImage: "square.and.pencil")
          }.help("Capture (⌘N)")
        }
        ToolbarItem {
          Button {
            model.isInspectorPresented.toggle()
          } label: {
            Image(systemName: "info.circle")
          }.help("Toggle inspector")
        }
      }.inspector(isPresented: $model.isInspectorPresented) {
        InspectorView(
          action: model.selectedAction,
          container: model.selectedContainer,
          childCounts: model.selectedContainerChildCounts,
          containerDescendantCount: {
            model.selectedContainerNode.map(model.liveDescendantCount) ?? 0
          },
          fieldsModel: model.actionFields,
          containerDetailModel: model.containerDetail,
          onDeleteContainer: { node in Task { await model.deleteContainer(node) } }
        ).inspectorColumnWidth(372)
      }
    }.task {
      // DO-114: one shared method, not two inline copies of "sync then
      // seed" — see ``AppFeature/AppModel/syncThenSeedOnActivate()``'s doc
      // for why the ordering is defense-in-depth (the create-fold guarantees
      // correctness on its own) and why it still lives in one place so the
      // launch and foreground call sites can't drift.
      await model.syncThenSeedOnActivate()
    }.onChange(of: scenePhase) { _, newPhase in
      guard newPhase == .active else { return }
      Task { await model.syncThenSeedOnActivate() }
    }.overlay(alignment: .bottom) {
      if let message = model.bannerMessage {
        SyncBanner(message: message, dismiss: model.dismissBanner)
      }
    }.sheet(item: $model.destination) { destination in
      // One sheet, one owner: capture / clarify / container-create are mutually
      // exclusive (``AppModel/Destination``), so a single `.sheet(item:)` at the
      // root presents whichever is active — replacing the earlier trio of
      // per-node sheets whose cross-hierarchy race silently dropped capture.
      switch destination {
      case .capture(let captureModel):
        CaptureSheet(
          model: captureModel,
          onCommit: { Task { await model.commitCapture() } },
          onCancel: { model.cancelCapture() }
        )
      case .clarify(let clarifyModel):
        ClarifyView(
          model: clarifyModel,
          onCommit: { Task { await model.commitClarify() } },
          onCancel: { model.cancelClarify() }
        )
      case .containerCreate(let containerModel):
        ContainerCreateSheet(
          model: containerModel,
          onCommit: { Task { await model.commitContainerCreate() } },
          onCancel: { model.cancelContainerCreate() }
        )
      }
    }
  }

  /// The main content region: the real ``ListFeature`` engage list for
  /// ``SidebarDestination/engage``, the real ``InboxFeature`` Inbox list for
  /// ``SidebarDestination/inbox``, the DO-36 ``PlanningFeature`` outline for
  /// ``SidebarDestination/planning``, the DO-20 tag-management surface for
  /// ``SidebarDestination/tags``, the DO-21 Settings surface for
  /// ``SidebarDestination/settings``, and the DO-25/DO-26 ``ReviewFeature``
  /// surface for ``SidebarDestination/review``.
  @ViewBuilder private var content: some View {
    switch model.selectedView {
    case .engage: ListView(model: model.list, selection: $model.selectedActionID)
    case .inbox:
      InboxView(
        model: model.inbox,
        onClarify: model.beginClarify,
        selection: $model.selectedActionID
      )
    case .tags: TagManagementView(model: model.tagManagement)
    case .settings: SettingsView(model: model.settings)
    case .planning:
      PlanningView(
        model: model.planning,
        selectedID: model.planningSelection,
        onSelect: model.selectPlanningNode
      )
    case .review: ReviewView(model: model.review)
    }
  }
}

/// A single-line, non-blocking banner surfacing the last sync outcome or local
/// write failure — dismissible, never modal.
private struct SyncBanner: View {
  let message: String
  let dismiss: () -> Void

  var body: some View {
    HStack {
      Text(message).font(.callout)
      Spacer()
      Button("Dismiss", action: dismiss).buttonStyle(.borderless)
    }.padding(8).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
  }
}

// MARK: - Previews

#Preview("App shell") {
  let _ = prepareDependencies {
    try? $0.bootstrapDatabase()
    // In-memory sync so the launch sync completes without a server.
    $0.apiClient = .mock(pullResponses: [.success(.init(mutations: [], cursor: .initial))])
  }

  AppView().frame(width: 960, height: 640)
}
