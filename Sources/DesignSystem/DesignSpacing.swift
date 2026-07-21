import CoreGraphics

/// The 4px spacing grid (`tokens/spacing.css`'s `--space-*`) plus the
/// semantic rhythm tokens (row height, gutter, pane padding) that keep
/// Planning's dense register and Engage's calmer one sharing the same system
/// at different rhythms (README.md, "Layout & density").
extension DesignTokens {
  public enum Spacing {
    public static let space0: CGFloat = 0
    public static let spacePx: CGFloat = 1
    public static let space0Point5: CGFloat = 2
    public static let space1: CGFloat = 4
    public static let space1Point5: CGFloat = 6
    public static let space2: CGFloat = 8
    public static let space2Point5: CGFloat = 10
    public static let space3: CGFloat = 12
    public static let space4: CGFloat = 16
    public static let space5: CGFloat = 20
    public static let space6: CGFloat = 24
    public static let space7: CGFloat = 28
    public static let space8: CGFloat = 32
    public static let space10: CGFloat = 40
    public static let space12: CGFloat = 48
    public static let space16: CGFloat = 64
    public static let space20: CGFloat = 80
    public static let space24: CGFloat = 96

    // MARK: Semantic rhythm

    /// Dense list/outline row (Planning).
    public static let rowHeight: CGFloat = 34
    /// iOS-min touch target / calmer Engage row.
    public static let rowHeightLarge: CGFloat = 44
    /// Page gutter.
    public static let gutter: CGFloat = 24
    /// Panel inner padding.
    public static let panePad: CGFloat = 16
  }
}
