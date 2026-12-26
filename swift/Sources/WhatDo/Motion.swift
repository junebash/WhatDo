import SwiftUI

/// Every animation the app makes, so the same kind of change moves the same way on every screen.
enum Motion {
  /// Rows arriving, leaving and changing places.
  static let list = Animation.snappy(duration: 0.3)
  /// A fold opening or closing.
  static let fold = Animation.snappy(duration: 0.25)
  /// One card, or one of its questions, taking another's place.
  static let card = Animation.smooth(duration: 0.28)
  /// A row's sign turning into the mark of what was decided.
  static let mark = Animation.snappy(duration: 0.18)
  /// One of the day's three stars landing.
  static let stamp = Animation.snappy(duration: 0.35, extraBounce: 0.2)
}

extension AnyTransition {
  /// The next card comes in from the side the last one didn't leave by.
  static var nextCard: AnyTransition {
    .asymmetric(
      insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity))
  }

  static var rise: AnyTransition { .move(edge: .bottom).combined(with: .opacity) }
}

/// Drawn from left to right, as a pen would.
struct DrawnIn: Transition {
  func body(content: Content, phase: TransitionPhase) -> some View {
    content.mask(alignment: .leading) {
      Rectangle().scaleEffect(x: phase == .willAppear ? 0 : 1, anchor: .leading)
    }
    .opacity(phase == .didDisappear ? 0 : 1)
  }
}
