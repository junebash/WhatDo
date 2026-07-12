import AppFeature
import Dependencies
import SwiftUI

@main
struct WhatDoApp: App {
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
    _model = State(wrappedValue: AppModel())
  }

  var body: some Scene {
    WindowGroup {
      AppView(model: model)
    }.commands {
      CommandGroup(replacing: .newItem) {
        Button("New Capture") { model.presentCapture() }.keyboardShortcut("n", modifiers: .command)
      }
    }
  }
}
