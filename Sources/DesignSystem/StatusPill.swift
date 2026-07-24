import SwiftUI

/// The lifecycle-status indicator (DO-98), in the handoff's two variants:
///
/// - ``Variant/dot``: a small filled dot + label in the status's foreground
///   color, used where the pill sits inside an already-dense row (Planning
///   container rows, Review cards) and a full pill would be too loud.
/// - ``Variant/solid``: a filled capsule (background tint, foreground label),
///   used where the status is itself the primary content — the Inline
///   Fields panel's Status field ("StatusPill solid", README.md).
///
/// Both variants read the same ``StatusStyle`` so a caller never
/// re-derives the fg/bg pair per variant.
public struct StatusPill: View {
  public enum Variant: Sendable { case dot, solid }

  private let style: StatusStyle
  private let variant: Variant

  public init(_ style: StatusStyle, variant: Variant = .dot) {
    self.style = style
    self.variant = variant
  }

  public var body: some View {
    switch variant {
    case .dot: dot
    case .solid: solid
    }
  }

  private var dot: some View {
    HStack(spacing: DesignTokens.Spacing.space1Point5) {
      Circle().fill(style.foreground).frame(width: 6, height: 6)
      Text(style.label).font(DesignTokens.Typography.sans(DesignTokens.Typography.textXs))
        .foregroundStyle(style.foreground)
    }
  }

  private var solid: some View {
    Text(style.label).font(
      DesignTokens.Typography.sans(DesignTokens.Typography.textXs, weight: .medium)
    ).foregroundStyle(style.foreground).padding(.horizontal, DesignTokens.Spacing.space2).padding(
      .vertical,
      DesignTokens.Spacing.space0Point5
    ).background(style.background, in: Capsule())
  }
}

#Preview("StatusPill — dot") {
  VStack(alignment: .leading, spacing: 8) {
    ForEach(StatusStyle.allCases, id: \.self) { style in StatusPill(style, variant: .dot) }
  }.padding()
}

#Preview("StatusPill — solid") {
  VStack(alignment: .leading, spacing: 8) {
    ForEach(StatusStyle.allCases, id: \.self) { style in StatusPill(style, variant: .solid) }
  }.padding()
}
