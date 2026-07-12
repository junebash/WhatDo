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
      SidebarView(selectedView: $model.selectedView, sidebar: model.sidebar, list: model.list)
        .navigationSplitViewColumnWidth(248)
    } detail: {
      content.toolbar {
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
