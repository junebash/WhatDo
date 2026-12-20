import SwiftUI
import WhatDoFeatures
import WhatDoStyle

/// The places in a sidebar, as a Mac window lays them out.
struct MainView: View {
  @Bindable var model: MainModel

  var body: some View {
    NavigationSplitView {
      List(selection: $model.place) {
        ForEach(MainModel.Place.allCases) { place in
          Label(place.title, systemImage: place.systemImage)
            .badge(model.badge(for: place))
        }
      }
      .navigationSplitViewColumnWidth(min: 150, ideal: 170)
    } detail: {
      PlaceView(model: model)
        .navigationTitle((model.place ?? .today).title)
        .navigationSubtitle(model.place == .today ? model.dateSubtitle : "")
        .problemBanners(model)
        .safeAreaInset(edge: .bottom, spacing: 0) { CaptureBar(model: model) }
        .mainChrome(model)
    }
  }
}
