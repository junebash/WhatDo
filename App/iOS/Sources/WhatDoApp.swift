import AppFeature
import Dependencies
import SwiftUI

// DO-16 (roadmap P14): the iOS app target's entry point, mirroring the macOS
// shell's `App/Sources/WhatDoApp.swift` as closely as the two platforms'
// scene models allow. Deliberately thin — like the macOS shell, this file's
// only job is installing the live dependency stack and handing off to
// `AppFeature`, which owns the actual UI. Where the Mac hands off to `AppView`
// (a three-region `NavigationSplitView`), iOS hands off to `AppTabView` — the
// DO-15 phone shell: a bottom tab bar over the SAME `AppModel`, with the
// action detail surfaced through `.inspector` (auto-presented as a sheet at
// compact width) instead of a pinned column. The surfaces themselves (engage,
// inbox, capture, clarify, inspector) are genuinely shared, not forked.
//
// Two differences from the macOS shell, both because the underlying platform
// capability doesn't exist on iOS:
//   - `WindowGroup`, not `Window`: iOS has no multi-window-per-app scene
//     model outside iPadOS multitasking, and `Window(_:id:content:)` is a
//     macOS-only scene type.
//   - No `CommandGroup`/⌘N and no `startGlobalHotKey()` call: both are
//     hardware-keyboard/menu-bar concepts `GlobalHotKey.swift` already
//     guards out of this module's iOS build (see that file's `#if
//     os(macOS)`). DO-14's on-screen capture button — the `AppTabView`
//     toolbar's Capture item, on every tab — is iOS's equivalent capture
//     entry point.
@main struct WhatDoApp: App {
  @State private var model: AppModel

  init() {
    // Identical bootstrap to the macOS shell: the same App-Group SQLite
    // store (now with the DO-100/DO-13 iOS Data Protection policy applied),
    // the same `ApiClient` pointed at `just run-server`'s default
    // `127.0.0.1:8080`. `try?` for the same reason the macOS shell uses it —
    // see its doc comment.
    try? prepareDependencies { try $0.bootstrapLiveApp() }
    let model = AppModel()
    _model = State(wrappedValue: model)
    // DO-24: the notification-scheduling loop is cross-platform (unlike
    // `startGlobalHotKey()`, which macOS alone calls) — see
    // `AppModel.startNotificationScheduling()`'s doc.
    model.startNotificationScheduling()
  }

  var body: some Scene { WindowGroup { AppTabView(model: model) } }
}
