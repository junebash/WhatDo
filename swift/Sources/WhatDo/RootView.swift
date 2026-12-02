import SwiftUI
import WhatDoFeatures

/// Signing in, then the places: each app lays out MainView its own way.
struct RootView: View {
  let model: AppModel

  var body: some View {
    switch model.root {
    case .signIn(let model): SignInView(model: model)
    case .main(let model): MainView(model: model)
    }
  }
}
