import SwiftUI
import WhatDoCore
import WhatDoFeatures
import WhatDoStyle

/// An action as it's shown: the same words, symbol and color in a swipe, a menu and a Mac's hover buttons.
protocol ShownAction: Hashable, Sendable {
  var title: String { get }
  var symbol: String { get }
  var fill: Color { get }
  var isDestructive: Bool { get }
}

extension TaskAction: ShownAction {
  var title: String {
    switch self {
    case .move(let move): move.title
    case .reopen: "Reopen"
    case .start: "Start"
    case .laterToday: "Later Today"
    case .tooBig: "Too Big…"
    }
  }

  var symbol: String {
    switch self {
    case .move(let move): move.symbol
    case .reopen: "circle"
    case .start: "play.fill"
    case .laterToday: "arrow.down"
    case .tooBig: "square.split.2x2"
    }
  }

  var fill: Color {
    switch self {
    case .move(.done): Palette.Fill.accent
    case .move(.today), .laterToday: Palette.Fill.today
    case .move(.tomorrow), .move(.day), .move(.waiting): Palette.Fill.ahead
    case .move(.backlog): Palette.Fill.backlog
    case .move(.drop): Palette.Fill.danger
    case .start: Palette.Fill.attention
    case .reopen, .tooBig: Palette.Fill.neutral
    }
  }

  var isDestructive: Bool { self == .move(.drop) }
}

extension RoutineAction: ShownAction {
  var title: String {
    switch self {
    case .done: Move.done.title
    case .notDone: "Not Done"
    case .doToday: "Do Today"
    case .unplan: "Unplan"
    case .moveToTomorrow, .putOffToTomorrow: Move.tomorrow.title
    case .putOff: "Put Off…"
    }
  }

  var symbol: String {
    switch self {
    case .done: Move.done.symbol
    case .notDone: "circle"
    case .doToday: Move.today.symbol
    case .unplan: "calendar.badge.minus"
    case .moveToTomorrow, .putOffToTomorrow: Move.tomorrow.symbol
    case .putOff: "clock.arrow.circlepath"
    }
  }

  var fill: Color {
    switch self {
    case .done: Palette.Fill.accent
    case .doToday: Palette.Fill.today
    case .moveToTomorrow, .putOffToTomorrow: Palette.Fill.ahead
    case .notDone, .unplan, .putOff: Palette.Fill.neutral
    }
  }

  var isDestructive: Bool { false }
}

extension View {
  /// Everything a row offers, from its one list: swipes both ways, a menu that adds `more`, and on a Mac the buttons
  /// that show while the pointer is on the row, less `onSign`, which the row's own sign already does.
  func rowActions<Action: ShownAction, More: View>(
    _ actions: RowActions<Action>, onSign: Action? = nil, perform: @escaping @MainActor (Action) async -> Void,
    @ViewBuilder more: () -> More
  ) -> some View {
    modifier(RowActionsModifier(actions: actions, onSign: onSign, perform: perform, more: more()))
  }
}

private struct RowActionsModifier<Action: ShownAction, More: View>: ViewModifier {
  let actions: RowActions<Action>
  let onSign: Action?
  let perform: @MainActor (Action) async -> Void
  let more: More
  #if os(macOS)
    @State private var hovering = false
  #endif

  func body(content: Content) -> some View {
    content
      #if os(macOS)
        .overlay(alignment: .trailing) { if hovering { hoverButtons } }
        .onHover { hovering = $0 }
      #endif
      .contextMenu {
        ForEach(actions.leading, id: \.self) { button($0) }
        Divider()
        ForEach(actions.trailing.filter { !$0.isDestructive }, id: \.self) { button($0) }
        more
        ForEach(actions.trailing.filter(\.isDestructive), id: \.self) { button($0, role: .destructive) }
      }
      .swipeActions(edge: .leading) { swipes(actions.leading) }
      .swipeActions(edge: .trailing) { swipes(actions.trailing) }
  }

  /// Without the destructive role, which would take the row out of the list before its mark shows.
  private func swipes(_ actions: [Action]) -> some View {
    ForEach(actions, id: \.self) { button($0).tint($0.fill) }
  }

  private func button(_ action: Action, role: ButtonRole? = nil) -> some View {
    Button(action.title, systemImage: action.symbol, role: role) { Task { await perform(action) } }
  }

  #if os(macOS)
    /// Over the row's end, so a row at rest gives them no room.
    private var hoverButtons: some View {
      HStack(spacing: 0) {
        ForEach((actions.leading + actions.trailing).filter { $0 != onSign && !$0.isDestructive }, id: \.self) {
          button($0).help($0.title)
        }
      }
      .labelStyle(HoverLabelStyle())
      .buttonStyle(.borderless)
      .padding(.horizontal, 4)
      .background(.regularMaterial, in: Capsule())
    }
  #endif
}

#if os(macOS)
  /// An icon with room around it that counts as the button, so the buttons meet with no dead gap between them.
  private struct HoverLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      configuration.icon.frame(width: 28, height: 26).contentShape(Rectangle())
    }
  }
#endif
