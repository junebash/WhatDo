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
          Label { Text(place.title) } icon: { Image(systemName: place.systemImage).foregroundStyle(Palette.accent) }
            .badge(model.badge(for: place))
        }
      }
      .navigationSplitViewColumnWidth(min: 150, ideal: 170)
    } detail: {
      PlaceView(model: model)
        .navigationTitle((model.place ?? .today).title)
        .navigationSubtitle(model.dateSubtitle)
        .toolbar {
          ToolbarItem { ContextFilter(model: model) }
          ToolbarItem { MoreMenu(model: model) }
        }
        .mainChrome(model) { EmptyView() }
    }
  }
}
