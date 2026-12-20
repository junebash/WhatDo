import SwiftUI
import WhatDoFeatures
import WhatDoStyle

@main
struct WhatDoApp: App {
  @State private var model = AppModel()

  var body: some Scene {
    WindowGroup {
      RootView(model: model)
        .tint(Palette.accent)
    }
  }
}
