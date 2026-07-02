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
  /// Install the live client stack this app runs on: the on-disk database
  /// (``DatabaseClient/bootstrapDatabase()``) plus an ``ApiClient`` pointed at
  /// `baseURL` — by default ``ApiClient/defaultBaseURL``, the same
  /// `127.0.0.1:8080` that `just run-server` binds. Call once, at the app
  /// entry point, via `prepareDependencies` — never in tests or previews,
  /// which install their own in-memory / mock stack instead.
  public mutating func bootstrapLiveApp(baseURL: URL = ApiClient.defaultBaseURL) throws {
    try bootstrapDatabase()
    apiClient = .live(baseURL: baseURL)
  }
}

// MARK: - Model

/// The composition root's observable model: holds the ``ListModel`` and drives
/// the sync triggers a standalone list doesn't own — sync once on launch, and
/// again every time the app returns to the foreground.
@MainActor @Observable public final class AppModel {
  /// The engage list, composed from the live (or test/preview-overridden)
  /// dependency stack.
  public let list: ListModel

  /// The last sync pass's non-blocking summary, mirrored from ``list`` for the
  /// root banner (PRD §8.10: a reject is surfaced, never silent, but also
  /// never blocks the user).
  public var bannerMessage: String? { list.syncSummary ?? list.lastErrorMessage }

  public init(list: ListModel = ListModel()) { self.list = list }

  /// Run one sync pass. Called on launch and whenever the app returns to the
  /// foreground; never throws to the caller — a transport failure becomes part
  /// of the banner message, same as a per-mutation reject.
  public func syncOnActivate() async { await list.syncNow() }
}

// MARK: - View

/// The app's root view: the engage list plus a dismissible, non-blocking
/// banner for the last sync pass's outcome.
public struct AppView: View {
  @State private var model: AppModel
  @Environment(\.scenePhase) private var scenePhase

  public init(model: AppModel = AppModel()) { _model = State(wrappedValue: model) }

  public var body: some View {
    ListView(model: model.list).task { await model.syncOnActivate() }.onChange(of: scenePhase) {
      _, newPhase in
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

#Preview("App root") {
  let _ = prepareDependencies {
    try? $0.bootstrapDatabase()
    // In-memory sync so the launch sync completes without a server.
    $0.apiClient = .mock(pullResponses: [.success(.init(mutations: [], cursor: .initial))])
  }

  AppView().frame(width: 480, height: 640)
}
