import AppFeature
import Dependencies
import SwiftUI

@main
struct WhatDoApp: App {
  init() {
    // Install the live client stack once, at the true app entry point: the
    // on-disk database plus an `ApiClient` pointed at `just run-server`'s
    // default `127.0.0.1:8080` (overridable via `API_BASE_URL`). `try?` because
    // a failure here still leaves a (reported) in-memory fallback rather than
    // crashing the app on launch.
    try? prepareDependencies { try $0.bootstrapLiveApp() }
  }

  var body: some Scene {
    WindowGroup {
      AppView()
    }
  }
}
