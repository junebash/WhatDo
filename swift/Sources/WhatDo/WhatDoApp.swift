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
        .frame(minWidth: 680, minHeight: 440)
    }
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("Capture") { model.main?.captureCommandTapped() }
          .keyboardShortcut("n")
          .disabled(model.main == nil)
      }
      CommandMenu("Go") {
        ForEach(MainModel.Place.allCases) { place in
          Button(place.title) { model.main?.go(to: place) }
            .keyboardShortcut(place.shortcut)
            .disabled(model.main == nil)
        }
      }
      CommandGroup(after: .appSettings) {
        Button("Sign Out…") { model.main?.signOutButtonTapped() }
          .disabled(model.main == nil)
      }
    }
  }
}

struct RootView: View {
  let model: AppModel

  var body: some View {
    switch model.root {
    case .signIn(let model): SignInView(model: model)
    case .main(let model): MainView(model: model)
    }
  }
}
