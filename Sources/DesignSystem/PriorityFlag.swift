import SharedModels
import SwiftUI

/// The priority indicator (DO-98): three ascending-height bars — **not**
/// triangles — where a level is encoded twice ("filled-count (3/2/1) AND
/// ascending height, so it's legible at 12px", README.md). All three bars are
/// always drawn at their fixed ascending heights; only the leftmost
/// `filledBarCount` take the level's color, the rest render in the border
/// tone, so the shape reads as "three bars" at a glance and the fill count
/// reads as the level on a second look.
///
/// Takes ``SharedModels/Priority`` directly (not a presentation-local enum,
/// unlike ``EnergyLevel``) since ``Priority`` is already a pure, UI-free value
/// type — introducing a parallel enum here would just be indirection.
/// ``Priority/none`` renders nothing: the handoff shows the flag "if high"
/// (i.e. conditionally), and hiding that decision inside the component means
/// every call site can render `PriorityFlag(action.priority)` unconditionally
/// instead of re-deriving the same `!= .none` check.
public struct PriorityFlag: View {
  private let priority: Priority

  public init(_ priority: Priority) { self.priority = priority }

  public var body: some View {
    if priority == .none {
      EmptyView()
    } else {
      HStack(alignment: .bottom, spacing: 2) {
        ForEach(0..<Self.barHeights.count, id: \.self) { index in
          RoundedRectangle(cornerRadius: 1).fill(
            index < filledBarCount ? color : DesignTokens.Color.borderStrong
          ).frame(width: 3, height: Self.barHeights[index])
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Priority")
      .accessibilityValue(priority.rawValue.capitalized)
    }
  }

  /// Ascending heights, left to right — the shape stays constant regardless
  /// of level; only the fill (see ``filledBarCount``) changes.
  private static let barHeights: [CGFloat] = [5, 8, 11]

  private var filledBarCount: Int {
    switch priority {
    case .none: 0
    case .low: 1
    case .medium: 2
    case .high: 3
    }
  }

  private var color: Color {
    switch priority {
    case .none: DesignTokens.Color.prioLow  // unreachable — body short-circuits `.none`
    case .low: DesignTokens.Color.prioLow
    case .medium: DesignTokens.Color.prioMed
    case .high: DesignTokens.Color.prioHigh
    }
  }
}

#Preview("PriorityFlag") {
  HStack(spacing: 16) {
    ForEach(Priority.allCases, id: \.self) { priority in
      VStack {
        PriorityFlag(priority)
        Text(priority.rawValue).font(.caption)
      }
    }
  }.padding()
}
