import SwiftUI
import WhatDoFeatures
import WhatDoStyle

/// The places as the system's tabs, each badged with its count of what wants a decision. Capture files to the Inbox
/// from every tab, in a bar above the keyboard. Before iOS 26 the bar is always there; on iOS 26 the tab bar's
/// accessory stands in for it until it's tapped, since the keyboard would cover a field in the accessory itself.
struct MainView: View {
  @Bindable var model: MainModel
  @State private var keyboardUp = false

  var body: some View {
    TabView(selection: Binding(get: { model.place ?? .today }, set: { model.go(to: $0) })) {
      ForEach(MainModel.Place.allCases) { place in
        Tab(place.title, systemImage: place.systemImage, value: place) {
          NavigationStack {
            PlaceView(model: model, place: place)
              .navigationTitle(place.title)
              .navigationBarTitleDisplayMode(.inline)
              .toolbar { toolbar(place) }
              .problemBanners(model)
              // Only under the tab in view: each tab's field would take the one focus the model has.
              .safeAreaInset(edge: .bottom, spacing: 0) {
                if place == (model.place ?? .today) { bottom.animation(Motion.list, value: model.line) }
              }
          }
        }
        .badge(model.badge(for: place))
      }
    }
    .captureAccessory(model)
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    .mainChrome(model)
  }

  @ToolbarContentBuilder
  private func toolbar(_ place: MainModel.Place) -> some ToolbarContent {
    ToolbarItem(placement: .principal) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(place.title).font(.headline)
        // The day's date in the system serif: the one trace of the journal's page on screen.
        if place == .today { Text(model.dateSubtitle).font(.subheadline).fontDesign(.serif).foregroundStyle(.secondary) }
      }
    }
    if place == model.place, model.canReorder {
      ToolbarItem(placement: .topBarTrailing) {
        Button(model.isReordering ? "Finish" : "Reorder", systemImage: model.isReordering ? "checkmark" : "arrow.up.arrow.down") {
          withAnimation(Motion.list) { model.reorderButtonTapped() }
        }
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

  /// Every field keeps the keyboard for the next entry, as on the web, so this is the way to put it away. It's drawn
  /// here since iOS 18 shows no keyboard toolbar from a tab's stack, and iOS 26 floats one over the capture field.
  private func putKeyboardAway() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }

  /// Above the tab bar or the keyboard: the capture bar, or while the accessory stands in for it, only what capture
  /// says back. Whichever it is has Done while a field is being typed in.
  @ViewBuilder private var bottom: some View {
    if #available(iOS 26, *), !model.isCaptureFocused {
      reply
      if keyboardUp {
        Button("Done") { putKeyboardAway() }
          .buttonStyle(.glass)
          .frame(maxWidth: .infinity, alignment: .trailing)
          .padding(.horizontal, 12)
          .padding(.bottom, 6)
      }
    } else {
      CaptureBar(model: model, typing: keyboardUp || model.isCaptureFocused, done: putKeyboardAway)
    }
  }

  /// What was just captured or decided, and the context the places are narrowed to, as a card over the list.
  @ViewBuilder private var reply: some View {
    let status = CaptureStatus(model: model)
    if !status.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        status
        NarrowedChip(model: model)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
      // As wide as the capture field under it.
      .padding(.horizontal, 21)
      .padding(.bottom, 6)
      .transition(.rise)
    } else if model.contextFilter != nil {
      NarrowedChip(model: model).padding(.bottom, 6)
    }
  }
}

extension View {
  /// The way to the capture bar as the tab bar's bottom accessory, where iOS 26 has one. It shows what was typed and
  /// not sent yet.
  @ViewBuilder
  fileprivate func captureAccessory(_ model: MainModel) -> some View {
    if #available(iOS 26, *) {
      tabViewBottomAccessory {
        Button { model.captureCommandTapped() } label: {
          HStack(spacing: 8) {
            Image(systemName: "plus").accessibilityHidden(true)
            Text(model.captureText.isEmpty ? "Capture" : model.captureText).lineLimit(1)
            Spacer()
          }
          .foregroundStyle(.secondary)
          .padding(.horizontal, 16)
          .frame(maxHeight: .infinity)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    } else {
      self
    }
  }
}
