import AppFeature
import Dependencies
import SwiftUI

@main struct WhatDoApp: App {
  @State private var model: AppModel

  init() {
    // Install the live client stack once, at the true app entry point: the
    // on-disk database plus an `ApiClient` pointed at `just run-server`'s
    // default `127.0.0.1:8080` (overridable via `API_BASE_URL`). `try?` because
    // a failure here still leaves a (reported) in-memory fallback rather than
    // crashing the app on launch.
    try? prepareDependencies { try $0.bootstrapLiveApp() }
    // `AppModel` — and transitively `ListModel`'s `@FetchAll`/`@Dependency`
    // graph — must be constructed *after* the line above installs the live
    // stack. A `@State` default initializer would run before `init()`'s body,
    // resolving against the wrong (default) dependency context, so it's built
    // explicitly here instead. Hoisted (rather than left to `AppView`'s own
    // lazy default) so the DO-32 ⌘N `CommandGroup` below has an `AppModel` to
    // call `presentCapture()` on.
    let model = AppModel()
    _model = State(wrappedValue: model)
    // DO-30: the one and only call site — see AppModel.startGlobalHotKey()'s doc
    // for why this must not move into AppModel.init(). If hand-verify (design §8
    // item 1) shows the chord registers but never fires because init() runs
    // before the run loop is fully up, move this call to a root-scene `.task`
    // or an AppDelegate `applicationDidFinishLaunching`.
    model.startGlobalHotKey()
    // DO-24: the one and only call site for the notification-scheduling loop
    // — see `AppModel.startNotificationScheduling()`/`NotificationReschedulerModel.start()`'s
    // docs for why this is kept out of `AppModel.init()`.
    model.startNotificationScheduling()
  }

  var body: some Scene {
    // Single-window scene, not `WindowGroup`: WhatDo is a one-window
    // `NavigationSplitView` shell, and `WindowGroup` contributes a stock "New
    // Window ⌘N" command plus (with default `allowsAutomaticWindowTabbing`) the
    // whole window-tabbing command set — which owned ⌘N and defeated the
    // `.newItem` replacement below, so ⌘N opened a tab instead of Capture.
    // `Window` contributes no New Window command and no tabbing, freeing ⌘N.
    Window("WhatDo", id: "main") { AppView(model: model) }.commands {
      CommandGroup(replacing: .newItem) {
        Button("New Capture") { model.presentCapture() }.keyboardShortcut("n", modifiers: .command)
      }
    }

    // DO-21: the native macOS Settings scene (⌘, — AppKit/SwiftUI wire this
    // shortcut up automatically for a `Settings` scene, no explicit
    // `.keyboardShortcut` needed). Hosts the SAME `AppModel.settings`
    // instance the sidebar's `SidebarDestination.settings` content-column
    // swap uses, not a second one, so a knob tuned through either window is
    // immediately visible in the other. `Settings` is a macOS-only scene
    // type (no iOS equivalent), matching `Window` above's platform
    // restriction — see `SidebarDestination.swift`'s doc comment for how iOS
    // reaches the identical `SettingsView` instead.
    Settings {
      SettingsView(model: model.settings).frame(minWidth: 420, idealWidth: 480, minHeight: 480)
    }
  }
}
