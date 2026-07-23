import AppFeature
import SwiftUI

@main struct WhatDoApp: App {
  // DO-117: the window no longer blocks on the database. The shell holds the
  // bootstrap state machine (``AppBootstrapModel``); the window renders
  // immediately (a spinner while `.loading`), the store is opened off the main
  // thread under a timeout, and an `AppModel` is handed back only once it
  // resolves — or, on timeout, a degraded in-memory one. This replaces the old
  // `init()` that ran a synchronous, unbounded open+migrate on the main thread
  // before the window existed, which hung the app windowlessly behind the
  // first-launch App-Group permission pane.
  //
  // `onReady` runs the start-of-life side effects that used to sit in `init()`
  // but must now wait until the model exists: DO-30's global hotkey and DO-24's
  // notification loop. Deferring `startGlobalHotKey()` to here is also strictly
  // safer for the run-loop timing its own doc frets about — it now runs from a
  // scene `.task`, after the window and run loop are up, not during `App.init`.
  @State private var bootstrap = AppBootstrapModel(onReady: { model in
    model.startGlobalHotKey()
    // DO-117: never reconcile notifications in the degraded in-memory fallback —
    // its empty action set would cancel the user's real pending notifications
    // (NotificationRescheduler cancels `pending − desired`).
    if model.persistenceWarning == nil { model.startNotificationScheduling() }
  })

  var body: some Scene {
    // Single-window scene, not `WindowGroup`: WhatDo is a one-window
    // `NavigationSplitView` shell, and `WindowGroup` contributes a stock "New
    // Window ⌘N" command plus (with default `allowsAutomaticWindowTabbing`) the
    // whole window-tabbing command set — which owned ⌘N and defeated the
    // `.newItem` replacement below, so ⌘N opened a tab instead of Capture.
    // `Window` contributes no New Window command and no tabbing, freeing ⌘N.
    Window("WhatDo", id: "main") {
      // DO-117: `AppRootView` shows the loading/ready/degraded states and swaps
      // in the real `AppView` only once the model is built against a resolved
      // store.
      AppRootView(model: bootstrap) { AppView(model: $0) }
    }.commands {
      CommandGroup(replacing: .newItem) {
        // The model may not exist yet while the store is still opening; ⌘N is
        // disabled until it does rather than referencing a nil model.
        Button("New Capture") { bootstrap.appModel?.presentCapture() }.keyboardShortcut(
          "n", modifiers: .command
        ).disabled(bootstrap.appModel == nil)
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
      Group {
        if let model = bootstrap.appModel {
          SettingsView(model: model.settings)
        } else {
          // DO-117: Settings (⌘,) can be opened before launch settles — show a
          // neutral placeholder rather than a model that doesn't exist yet.
          ProgressView().padding()
        }
      }.frame(minWidth: 420, idealWidth: 480, minHeight: 480)
    }
  }
}
