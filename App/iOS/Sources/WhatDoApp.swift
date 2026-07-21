import AppFeature
import Dependencies
import SwiftUI

// DO-16 (roadmap P14): the iOS app target's entry point, mirroring the macOS
// shell's `App/Sources/WhatDoApp.swift` as closely as the two platforms'
// scene models allow. Deliberately thin — like the macOS shell, this file's
// only job is installing the live dependency stack and handing off to
// `AppFeature`'s `AppView`, which is genuinely shared: no iOS-specific fork
// of the three-region shell exists or is planned here. DO-15 (iOS
// navigation) is the ticket that replaces `AppView`'s `NavigationSplitView`
// with a phone-shaped tab/stack nav; until then this gives iOS the exact
// same reactive, sync-then-seed-driven surfaces the Mac has, just presented
// through SwiftUI's automatic compact-width collapse of `NavigationSplitView`
// rather than a purpose-built iOS shell.
//
// Two differences from the macOS shell, both because the underlying platform
// capability doesn't exist on iOS:
//   - `WindowGroup`, not `Window`: iOS has no multi-window-per-app scene
//     model outside iPadOS multitasking, and `Window(_:id:content:)` is a
//     macOS-only scene type.
//   - No `CommandGroup`/⌘N and no `startGlobalHotKey()` call: both are
//     hardware-keyboard/menu-bar concepts `GlobalHotKey.swift` already
//     guards out of this module's iOS build (see that file's `#if
//     os(macOS)`). DO-14 (on-screen capture button) is iOS's equivalent
//     capture entry point; `AppView`'s toolbar Capture button (DO-31) already
//     covers this today since it's shared, not macOS-only.
@main
struct WhatDoApp: App {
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
  }

  var body: some Scene {
    WindowGroup {
      AppView(model: model)
    }
  }
}
