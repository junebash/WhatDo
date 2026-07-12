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
import ListFeature
import SharedAPI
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
  public mutating func bootstrapLiveApp(baseURL: URL = ApiClient.defaultBaseURL) throws {
    try bootstrapDatabase(path: WhatDoDatabase.appGroupDatabasePath())
    apiClient = .live(baseURL: baseURL)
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

  /// Which top-level nav destination is showing in the content region. Only
  /// ``SidebarDestination/engage`` hosts real content in this issue.
  public var selectedView: SidebarDestination = .engage

  /// Whether the inspector pane is open, toggled by the toolbar's (i) button.
  public var isInspectorPresented: Bool = false

  /// The in-progress quick-capture sheet's model, or `nil` when not presented
  /// (PRD §8.7, DO-32). Minted fresh by ``presentCapture()`` each time — a
  /// long-lived draft would leak stale text into the next presentation, and
  /// capture is meant to be a single fire-once gesture.
  public var capture: CaptureModel?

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
  @ObservationIgnored var hotKeyCenter: GlobalHotKeyCenter?

  /// The last sync pass's non-blocking summary, mirrored from ``list`` for the
  /// root banner (PRD §8.10: a reject is surfaced, never silent, but also
  /// never blocks the user).
  public var bannerMessage: String? { list.syncSummary ?? list.lastErrorMessage }

  public init(list: ListModel = ListModel(), sidebar: SidebarModel = SidebarModel()) {
    self.list = list
    self.sidebar = sidebar
  }

  /// Run one sync pass. Called on launch and whenever the app returns to the
  /// foreground; never throws to the caller — a transport failure becomes part
  /// of the banner message, same as a per-mutation reject.
  public func syncOnActivate() async { await list.syncNow() }

  /// Open the quick-capture sheet (PRD §8.7) with a blank draft. The single
  /// entry point ⌘N, the sidebar's Capture button, the app-chrome toolbar
  /// button (DO-31), and DO-30's global shortcut (via ``summonCapture()``)
  /// all call. A no-op while a draft is already up: the ⌘N menu command
  /// stays enabled behind the window-modal sheet on macOS, and re-minting
  /// the model there would swap the sheet out under the user and silently
  /// drop whatever they had typed.
  public func presentCapture() {
    guard capture == nil else { return }
    capture = CaptureModel()
  }

  /// Dismiss the sheet without capturing.
  public func cancelCapture() { capture = nil }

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
    self.capture = nil
    await list.syncNow()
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
        selectedView: $model.selectedView, sidebar: model.sidebar, list: model.list,
        onCapture: model.presentCapture
      ).navigationSplitViewColumnWidth(248)
    } detail: {
      content.toolbar {
        // DO-31: the app-chrome capture affordance (PRD §8.7). Attached to
        // `content` — outside the `selectedView` switch — so it renders on
        // every top-level surface (engage/planning/inbox/review) through one
        // declaration, and, because SwiftUI toolbars *compose* rather than
        // replace, it survives as DO-29/Planning/Review later add their own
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
        InspectorView().inspectorColumnWidth(372)
      }
    }.task { await model.syncOnActivate() }.onChange(of: scenePhase) { _, newPhase in
      guard newPhase == .active else { return }
      Task { await model.syncOnActivate() }
    }.overlay(alignment: .bottom) {
      if let message = model.bannerMessage {
        SyncBanner(message: message) {
          model.list.lastErrorMessage = nil
          model.list.dismissSyncSummary()
        }
      }
    }.sheet(item: $model.capture) { captureModel in
      CaptureSheet(
        model: captureModel, onCommit: { Task { await model.commitCapture() } },
        onCancel: { model.cancelCapture() })
    }
  }

  /// The main content region: the real ``ListFeature`` engage list for
  /// ``SidebarDestination/engage``; a bare placeholder for the other three nav
  /// destinations, which have no feature content yet (DO-29 and the
  /// not-yet-filed Planning/Review surfaces).
  @ViewBuilder private var content: some View {
    switch model.selectedView {
    case .engage: ListView(model: model.list)
    case .planning, .inbox, .review:
      ContentUnavailableView(
        model.selectedView.title, systemImage: model.selectedView.systemImage,
        description: Text("Coming soon."))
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
