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
  /// inbox / review), a per-tab `NavigationStack`, and the action detail
  /// surfaced via `.inspector` — which SwiftUI auto-presents as a sheet at
  /// iPhone-compact width, so the shared ``InspectorView`` needs no iOS fork.
  ///
  /// The launch/foreground sync triggers, the mutually-exclusive capture /
  /// clarify / container-create `.sheet`, the inspector, and the non-blocking
  /// sync banner are all attached **once at the `TabView` root**, never per
  /// tab. Per-tab attachment would be actively wrong: a per-tab `.task` re-runs
  /// a full sync on every tab switch, and a per-tab `.sheet(item:)` re-creates
  /// the cross-hierarchy race that made the macOS shell drop capture (see
  /// ``AppModel/destination``). One owner, at the root, for each.
  public struct AppTabView: View {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    public init(model: AppModel = AppModel()) { _model = State(wrappedValue: model) }

    /// The top-level destinations the tab bar exposes, in bar order — the four
    /// §13 primary surfaces DO-15 names. A deliberate subset of
    /// ``SidebarDestination/allCases``: ``SidebarDestination/tags`` stays a
    /// macOS-sidebar surface for now (its iOS home is DO-20's concern, not this
    /// navigation ticket's), and the Areas/Projects tree the macOS sidebar
    /// renders is likewise deferred to DO-22's iOS browsing surface. Keeping
    /// the bar to these four avoids pre-empting either ticket's design.
    private static let tabs: [SidebarDestination] = [.engage, .planning, .inbox, .review]

    public var body: some View {
      TabView(selection: $model.selectedView) {
        ForEach(Self.tabs) { destination in
          NavigationStack {
            surface(for: destination).navigationTitle(destination.title)
              .navigationBarTitleDisplayMode(.inline).toolbar {
                // DO-14: the on-screen capture affordance. Attached inside the
                // per-tab `NavigationStack` so it renders on EVERY top-level
                // surface through one declaration — the iOS analogue of the
                // macOS toolbar button (DO-31) and ⌥Space hotkey (DO-30), a
                // concept iOS lacks. Re-entry is a structural no-op inside
                // ``AppModel/presentCapture()``, so the button needs no
                // `.disabled` gate.
                ToolbarItem(placement: .primaryAction) {
                  Button(action: model.presentCapture) {
                    Label("Capture", systemImage: "square.and.pencil")
                  }
                }
              }
          }.tabItem { Label(destination.title, systemImage: destination.systemImage) }.tag(
            destination
          )
          // DO-25: the unobtrusive needs-review count rides the Review tab as a
          // standard tab badge (never a notification). `.badge(0)` renders
          // nothing, so only the Review tab ever shows one.
          .badge(destination == .review ? model.review.dueCount : 0)
        }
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
          action: model.selectedAction, container: model.selectedContainer,
          childCounts: model.selectedContainerChildCounts, fieldsModel: model.actionFields,
          containerDetailModel: model.containerDetail)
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
            Button("Dismiss") {
              model.list.lastWriteErrorMessage = nil
              model.list.dismissSyncSummary()
            }.buttonStyle(.borderless)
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
            model: captureModel, onCommit: { Task { await model.commitCapture() } },
            onCancel: { model.cancelCapture() })
        case .clarify(let clarifyModel):
          ClarifyView(
            model: clarifyModel, onCommit: { Task { await model.commitClarify() } },
            onCancel: { model.cancelClarify() })
        case .containerCreate(let containerModel):
          ContainerCreateSheet(
            model: containerModel, onCommit: { Task { await model.commitContainerCreate() } },
            onCancel: { model.cancelContainerCreate() })
        }
      }
    }

    /// The surface hosted in a given tab — the iOS counterpart of ``AppView``'s
    /// private `content`, resolving each ``SidebarDestination`` to the same
    /// shared feature view — engage, inbox, planning (DO-36), and review
    /// (DO-25/DO-26) all host their real surfaces, wired to the same selection
    /// binding that drives the inspector.
    @ViewBuilder private func surface(for destination: SidebarDestination) -> some View {
      switch destination {
      case .engage: ListView(model: model.list, selection: $model.selectedActionID)
      case .inbox:
        InboxView(
          model: model.inbox, onClarify: model.beginClarify, selection: $model.selectedActionID)
      case .tags: TagManagementView(model: model.tagManagement)
      // Settings landed in a parallel ticket (DO-21) after this shell's
      // four-tab subset was chosen; the surface renders fine here if routed
      // to, but its iOS entry point (a fifth tab? a gear in a toolbar?) is an
      // open navigation-design call — flagged for June rather than pre-empted.
      case .settings: SettingsView(model: model.settings)
      // DO-36's Planning outline landed in a parallel ticket the same
      // stretch — same wiring as the macOS `AppView` content switch.
      case .planning:
        PlanningView(
          model: model.planning, selectedID: model.planningSelection,
          onSelect: model.selectPlanningNode)
      case .review: ReviewView(model: model.review)
      }
    }
  }
#endif
