// AppTabView
//
// The iOS app shell (DO-15, roadmap P14). A separate file from the macOS
// `AppView` (AppFeature.swift) rather than a fork of it: the two platforms
// present the SAME `AppModel` through genuinely different chrome, and keeping
// each shell's layout in its own `#if`-gated file is clearer than one view
// riddled with per-platform branches. Everything below the chrome — the
// engage list, inbox, the inspector detail, the capture/clarify/
// container-create sheets, the sync lifecycle — is the identical shared
// feature the Mac uses, reached through the identical `AppModel` surface.

#if os(iOS)
  import CaptureFeature
  import InboxFeature
  import ListFeature
  import PlanningFeature
  import ReviewFeature
  import SwiftUI

  /// The iOS root view: a phone-shaped `TabView` over `AppModel`.
  ///
  /// macOS shows sidebar / content / inspector as three simultaneous columns
  /// (`NavigationSplitView`); a phone can't, so this collapses the same state
  /// into a bottom tab bar for the top-level destinations (engage / planning /
  /// inbox / review / more), a per-tab `NavigationStack`, and the action
  /// detail surfaced via `.inspector` — which SwiftUI auto-presents as a
  /// sheet at iPhone-compact width, so the shared ``InspectorView`` needs no
  /// iOS fork.
  ///
  /// The launch/foreground sync triggers, the mutually-exclusive capture /
  /// clarify / container-create `.sheet`, the inspector, and the non-blocking
  /// sync banner are all attached **once at the `TabView` root**, never per
  /// tab. Per-tab attachment would be actively wrong: a per-tab `.task` re-runs
  /// a full sync on every tab switch, and a per-tab `.sheet(item:)` re-creates
  /// the cross-hierarchy race that made the macOS shell drop capture (see
  /// ``AppModel/destination``). One owner, at the root, for each.
  ///
  /// ## DO-122: reaching Tags and Settings
  ///
  /// Through DO-122 this bar tab-ified only ``SidebarDestination/iOSPrimaryTabs``
  /// (engage / planning / inbox / review); ``SidebarDestination/tags`` and
  /// ``SidebarDestination/settings`` rendered fine if routed to but had no
  /// iOS entry point at all. Designed twice before picking a fix:
  ///
  /// 1. **A toolbar gear button**, mirroring how many apps reach Settings.
  ///    Rejected: it would need to render on every tab's `NavigationStack`
  ///    (Settings is reachable from anywhere today, via macOS's sidebar), so
  ///    it'd be six toolbar items competing with Capture for the same corner
  ///    — and it still leaves Tags with nowhere to go, since Tags isn't a
  ///    setting, it's an independent content surface with its own model
  ///    (``TagManagementModel``). Two different ad hoc affordances for two
  ///    orphaned destinations isn't a navigation design, it's two patches.
  /// 2. **A sixth tab per orphaned destination.** Rejected on HIG grounds:
  ///    Apple's tab-bar guidance treats five as the practical ceiling before
  ///    reaching for an overflow pattern, and six flat tabs for a phone-width
  ///    bar (bumping to seven the next time something else needs a home) is
  ///    exactly what that guidance warns against.
  ///
  /// The shipped design: a fifth **"More" tab** (`ellipsis.circle`, Apple's
  /// own overflow-tab convention — Music/App Store/Settings.app all use this
  /// exact pattern) whose `NavigationStack` roots at a plain list of
  /// ``SidebarDestination/iOSSecondaryDestinations`` and pushes into that
  /// destination's real ``surface(for:)`` on tap. This reuses the existing
  /// "list of destination rows with title + systemImage" shape
  /// ``SidebarDestination`` already carries for macOS's own sidebar, costs
  /// one enum property (the primary/secondary split lives on
  /// ``SidebarDestination`` itself, testable without iOS), and scales: a
  /// future orphaned destination lands in More automatically rather than
  /// forcing another navigation-design ticket.
  public struct AppTabView: View {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    public init(model: AppModel = AppModel()) { _model = State(wrappedValue: model) }

    /// The top-level destinations the tab bar gives their own tab, in bar
    /// order — see ``SidebarDestination/iOSPrimaryTabs``, the shared source
    /// of truth `AppFeatureTests` also asserts against.
    private static let tabs = SidebarDestination.iOSPrimaryTabs

    /// The destinations reachable through the "More" tab's row list instead
    /// — see ``SidebarDestination/iOSSecondaryDestinations``.
    private static let moreDestinations = SidebarDestination.iOSSecondaryDestinations

    /// The tab bar's own selection identity: one case per primary tab plus a
    /// single `more` case standing in for every ``moreDestinations`` entry.
    /// Deliberately NOT `SidebarDestination` itself — `TabView(selection:)`
    /// needs exactly one `.tag()` per visible tab, and Tags/Settings are two
    /// destinations sharing one tab, so no single `SidebarDestination` value
    /// can be that tab's tag without either picking one destination to
    /// represent both (breaking the other) or growing `SidebarDestination`
    /// itself a synthetic "more" case that macOS's sidebar/content switch
    /// would then have to special-case for nothing. Kept private and iOS-only
    /// — the content-column concept the rest of the app shares stays exactly
    /// ``SidebarDestination``, unchanged.
    private enum Tab: Hashable {
      case primary(SidebarDestination)
      case more
    }

    /// Normalizes `model.selectedView` into the bar's `Tab` selection, and
    /// writes back through it — the DO-122 dead-state guard. Reading
    /// `model.selectedView` fresh on every `get()` (rather than seeding a
    /// local `@State` once) means ANY value `selectedView` holds when this
    /// view appears or changes — not just today's one path, tapping a tab —
    /// resolves to a real, visible tab: a value in ``tabs`` selects that
    /// primary tab; anything else, including a value some future
    /// persisted-selection restore delivers before this view ever runs,
    /// selects `more`. There is no `SidebarDestination` this can't place.
    private var selectedTab: Binding<Tab> {
      Binding(
        get: { Self.tabs.contains(model.selectedView) ? .primary(model.selectedView) : .more },
        set: { newTab in
          switch newTab {
          case .primary(let destination): model.selectedView = destination
          case .more:
            // `more`'s own tab body always renders real content (the row
            // list), never `surface(for:)` directly, so this is bookkeeping,
            // not a navigation — but it must still land on a
            // `moreDestinations` value: leaving a `tabs` value in place here
            // would make the very next `get()` normalize back to that
            // primary tab, bouncing the bar straight off the tab the user
            // just tapped. Defaults to the first secondary destination; the
            // guard also covers the non-tap case — a `model.selectedView`
            // some future caller sets to a secondary value before this view
            // ever renders is left untouched, so `get()` still resolves to
            // `.more` on the very first render (the DO-122 dead-state case).
            if !Self.moreDestinations.contains(model.selectedView) {
              if let first = Self.moreDestinations.first { model.selectedView = first }
            }
          }
        }
      )
    }

    /// DO-14's on-screen capture affordance, shared by every tab's
    /// `NavigationStack` — the iOS analogue of the macOS toolbar button
    /// (DO-31) and ⌥Space hotkey (DO-30). Factored out (rather than repeated
    /// once per primary tab and again for More) now that More is a second,
    /// non-`ForEach` call site. Re-entry is a structural no-op inside
    /// ``AppModel/presentCapture()``, so the button needs no `.disabled`
    /// gate.
    @ToolbarContentBuilder private var captureToolbar: some ToolbarContent {
      ToolbarItem(placement: .primaryAction) {
        Button(action: model.presentCapture) { Label("Capture", systemImage: "square.and.pencil") }
      }
    }

    public var body: some View {
      TabView(selection: selectedTab) {
        ForEach(Self.tabs) { destination in
          NavigationStack {
            surface(for: destination).navigationTitle(destination.title)
              .navigationBarTitleDisplayMode(.inline).toolbar { captureToolbar }
          }.tabItem { Label(destination.title, systemImage: destination.systemImage) }.tag(
            Tab.primary(destination)
          )
          // DO-25: the unobtrusive needs-review count rides the Review tab as a
          // standard tab badge (never a notification). `.badge(0)` renders
          // nothing, so only the Review tab ever shows one.
          .badge(destination == .review ? model.review.dueCount : 0)
        }
        moreTab
      }.task {
        // DO-114: the one shared "sync then seed" method, same call site the
        // macOS shell's launch `.task` uses — see
        // ``AppModel/syncThenSeedOnActivate()`` for why the order is
        // defense-in-depth and why it lives in one place.
        await model.syncThenSeedOnActivate()
      }.onChange(of: scenePhase) { _, newPhase in
        guard newPhase == .active else { return }
        Task { await model.syncThenSeedOnActivate() }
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
        )
      }.onChange(of: model.isInspectorPresented) { _, presented in
        // A user-driven dismiss (swipe-down / collapse) writes `false` through
        // the binding above. Route it to the model so the selection clears and
        // re-tapping the same row can reopen the pane — see
        // ``AppModel/inspectorWasDismissed()`` for why the didSet guard makes
        // this necessary. A programmatic reopen sets `true`, which we ignore.
        if !presented { model.inspectorWasDismissed() }
      }.overlay(alignment: .bottom) {
        // The same non-blocking last-sync banner the macOS shell shows (PRD
        // §8.10). Inlined rather than sharing AppFeature.swift's `SyncBanner`,
        // which is file-private there; a dozen lines of duplication is cheaper
        // than widening that type's visibility for one more caller.
        if let message = model.bannerMessage {
          HStack {
            Text(message).font(.callout)
            Spacer()
            Button("Dismiss", action: model.dismissBanner).buttonStyle(.borderless)
          }.padding(8).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
        }
      }.sheet(item: $model.destination) { destination in
        // One sheet, one owner — the identical switch the macOS `AppView`
        // drives (``AppModel/Destination``): capture / clarify / container-
        // create are mutually exclusive, so a single root `.sheet(item:)`
        // presents whichever is active.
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

    /// The DO-122 "More" tab: a plain row list of
    /// ``SidebarDestination/iOSSecondaryDestinations`` (today Tags and
    /// Settings) that pushes into that destination's real ``surface(for:)``
    /// on tap — the same "list of destination rows" shape macOS's own
    /// sidebar already renders, scoped to the destinations that don't get
    /// their own tab. Always shows real content (the row list itself, or a
    /// pushed surface), never a blank pane, regardless of what
    /// `model.selectedView` holds when this tab is selected.
    @ViewBuilder private var moreTab: some View {
      NavigationStack {
        List(Self.moreDestinations) { destination in
          NavigationLink(value: destination) {
            Label(destination.title, systemImage: destination.systemImage)
          }
        }.navigationTitle("More").toolbar { captureToolbar }.navigationDestination(
          for: SidebarDestination.self
        ) { destination in
          surface(for: destination).navigationTitle(destination.title)
            .navigationBarTitleDisplayMode(.inline).toolbar { captureToolbar }
        }
      }.tabItem { Label("More", systemImage: "ellipsis.circle") }.tag(Tab.more)
    }

    /// The surface hosted in a given tab — the iOS counterpart of ``AppView``'s
    /// private `content`, resolving each ``SidebarDestination`` to the same
    /// shared feature view — engage, inbox, planning (DO-36), and review
    /// (DO-25/DO-26) all host their real surfaces, wired to the same selection
    /// binding that drives the inspector. Also the surface `moreTab` pushes to
    /// for ``SidebarDestination/tags``/``SidebarDestination/settings``.
    @ViewBuilder private func surface(for destination: SidebarDestination) -> some View {
      switch destination {
      case .engage: ListView(model: model.list, selection: $model.selectedActionID)
      case .inbox:
        InboxView(
          model: model.inbox,
          onClarify: model.beginClarify,
          selection: $model.selectedActionID
        )
      case .tags: TagManagementView(model: model.tagManagement)
      // DO-122 gave Settings (DO-21) and Tags (above) their iOS entry point:
      // both render here exactly as they always did, reached via `moreTab`
      // instead of a primary tab.
      case .settings: SettingsView(model: model.settings)
      // DO-36's Planning outline landed in a parallel ticket the same
      // stretch — same wiring as the macOS `AppView` content switch.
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
#endif
