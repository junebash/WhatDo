import AppFeature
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
  // DO-117: identical bootstrap decoupling to the macOS shell — the window shows
  // immediately while the App-Group store (with the DO-100/DO-13 iOS Data
  // Protection policy) opens off the main thread under a timeout, handing back
  // an `AppModel` only once it resolves (or a degraded in-memory one on
  // timeout). This replaces the old `init()` that opened the store synchronously
  // on the main thread before the window existed. `onReady` runs DO-24's
  // cross-platform notification loop (there is no macOS-only `startGlobalHotKey`
  // here) once the model exists.
  @State private var bootstrap = AppBootstrapModel(onReady: { model in
    // DO-117: skip notification scheduling in the degraded fallback — reconciling
    // against the empty throwaway store would cancel the user's real pending
    // notifications (see the macOS shell).
    if model.persistenceWarning == nil { model.startNotificationScheduling() }
  })

  var body: some Scene { WindowGroup { AppRootView(model: bootstrap) { AppTabView(model: $0) } } }
}
