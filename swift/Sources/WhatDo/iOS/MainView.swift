import SwiftUI
import WhatDoFeatures
import WhatDoStyle

/// The web's phone layout: the place's title, date and tools at the top; at the bottom the Now strip, the places'
/// tabs and the capture field, which files to the Inbox whichever place is open.
struct MainView: View {
  @Bindable var model: MainModel

  var body: some View {
    NavigationStack {
      PlaceView(model: model)
        .navigationTitle((model.place ?? .today).title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .principal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text((model.place ?? .today).title).font(.headline)
              Text(model.dateSubtitle).font(.subheadline).foregroundStyle(.secondary)
            }
          }
          ToolbarItem(placement: .topBarTrailing) { ContextFilter(model: model) }
          ToolbarItem(placement: .topBarTrailing) { MoreMenu(model: model) }
          // Every field keeps the keyboard for the next entry, as on the web, so this is the way to put it away.
          ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") {
              UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
          }
          ToolbarItem(placement: .topBarLeading) {
            Menu {
              Button("Sign Out…", role: .destructive) { model.signOutButtonTapped() }
            } label: {
              Image(systemName: "person.crop.circle")
            }
          }
        }
        .mainChrome(model) { Tabs(model: model) }
    }
  }
}

/// The places as the web's tab row, each with its count of what wants a decision.
private struct Tabs: View {
  let model: MainModel

  var body: some View {
    HStack(spacing: 0) {
      ForEach(MainModel.Place.allCases) { place in
        let current = (model.place ?? .today) == place
        Button { model.go(to: place) } label: {
          VStack(spacing: 2) {
            Image(systemName: place.systemImage).font(.system(size: 18))
            HStack(spacing: 3) {
              Text(place.title)
              let badge = model.badge(for: place)
              if badge > 0 {
                Text("\(badge)")
                  .font(.caption2.bold())
                  .padding(.horizontal, 5)
                  .background(Palette.review, in: Capsule())
                  .overlay(Capsule().strokeBorder(Palette.reviewBorder))
              }
            }
            .font(.caption)
            .lineLimit(1)
          }
          .foregroundStyle(current ? Palette.accent : Palette.textMuted)
          .fontWeight(current ? .semibold : .regular)
          .frame(maxWidth: .infinity, minHeight: 44)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
      }
    }
    // Like the system tab bar, the tabs stop growing with the text size: a word split across lines is no label.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }
}
