import SwiftUI

/// The energy indicator (DO-98): three **equal**-height bars, deliberately
/// distinct from ``PriorityFlag``'s ascending shape (README.md: "3 equal
/// bars, distinct from priority's ascending bars") so the two glyphs are
/// never confused at a glance even though both use a filled-bar-count
/// encoding.
public struct EnergyMeter: View {
  private let level: EnergyLevel

  public init(_ level: EnergyLevel) { self.level = level }

  public var body: some View {
    HStack(alignment: .center, spacing: 2) {
      ForEach(0..<3, id: \.self) { index in
        RoundedRectangle(cornerRadius: 1).fill(
          index < level.filledBarCount ? level.color : DesignTokens.Color.borderStrong
        ).frame(width: 3, height: 8)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Energy")
    .accessibilityValue(level.label)
  }
}

#Preview("EnergyMeter") {
  HStack(spacing: 16) {
    ForEach(EnergyLevel.allCases, id: \.self) { level in
      VStack {
        EnergyMeter(level)
        Text(level.label).font(.caption)
      }
    }
  }.padding()
}
