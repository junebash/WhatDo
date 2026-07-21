import CoreGraphics

/// The handoff's radius scale (`tokens/radius.css`): soft 6px as the default,
/// stepping up for cards/popovers/sheets, and a full pill for capsule shapes.
extension DesignTokens {
  public enum Radius {
    public static let xs: CGFloat = 3
    public static let sm: CGFloat = 5
    /// Default — buttons, inputs, pills.
    public static let md: CGFloat = 6
    /// Cards, popovers.
    public static let lg: CGFloat = 8
    /// Sheets, large panels.
    public static let xl: CGFloat = 12
    public static let xl2: CGFloat = 16
    public static let pill: CGFloat = 999
  }
}
