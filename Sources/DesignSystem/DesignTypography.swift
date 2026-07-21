import SwiftUI

// The handoff specifies Space Grotesk (sans/display/numerals) + Space Mono
// (ledger/dates/coefficients), both Google-Fonts-CDN-loaded in the reference
// prototype with no shipped `.woff2` binaries (`DESIGN_SYSTEM_README.md`
// Caveats). The handoff explicitly sanctions a native substitution as long as
// the *roles* stay identical: "On macOS you may either bundle those two
// Google fonts or, if you prefer native, substitute SF Pro + SF Mono — but
// keep the roles identical" (`README.md`, Fidelity). This module takes that
// substitution — SF Pro (`.system`) for sans/display, SF Mono (`.system(...,
// design: .monospaced)`) for the ledger/numeral role — rather than bundling
// third-party font binaries, in keeping with the "no new third-party
// dependencies" constraint on this work. Bundling Space Grotesk/Space Mono
// remains available as later, purely additive polish; see the discovered-
// issues note in this ticket's completion report.
extension DesignTokens {
  public enum Typography {
    // MARK: Type scale (px in the handoff; used as point sizes here)

    public static let text2xs: CGFloat = 11
    public static let textXs: CGFloat = 12
    public static let textSm: CGFloat = 13  // dense UI default
    public static let textBase: CGFloat = 14  // comfortable body
    public static let textMd: CGFloat = 15
    public static let textLg: CGFloat = 17
    public static let textXl: CGFloat = 20
    public static let text2xl: CGFloat = 24
    public static let text3xl: CGFloat = 32
    public static let text4xl: CGFloat = 42
    public static let text5xl: CGFloat = 56

    // MARK: Weights

    public static let weightRegular: Font.Weight = .regular
    public static let weightMedium: Font.Weight = .medium
    public static let weightSemibold: Font.Weight = .semibold
    public static let weightBold: Font.Weight = .bold

    // MARK: Letter-spacing (applied via `.tracking(_:)`, in points — the
    // handoff's `em` values are converted per call site since tracking scales
    // with the font size it's applied to)

    /// Big display sizes want a touch of negative tracking (handoff `-0.03em`).
    public static func trackingDisplay(at size: CGFloat) -> CGFloat { size * -0.03 }
    /// All-caps micro-labels/eyebrows want a touch of positive tracking
    /// (handoff `+0.04em`) so the extra letter-spacing keeps them legible.
    public static func trackingLabel(at size: CGFloat) -> CGFloat { size * 0.04 }

    // MARK: Semantic font builders

    /// The sans/display/numeral role (Space Grotesk in the handoff; SF Pro
    /// here — see this file's header).
    public static func sans(_ size: CGFloat, weight: Font.Weight = weightRegular) -> Font {
      .system(size: size, weight: weight, design: .default)
    }

    /// The ledger/trace/date/coefficient role (Space Mono in the handoff; SF
    /// Mono here). Anywhere numbers must align in a column, or the urgency
    /// engine is showing its work, use this — never ``sans``.
    public static func mono(_ size: CGFloat, weight: Font.Weight = weightRegular) -> Font {
      .system(size: size, weight: weight, design: .monospaced)
    }

    /// An ALL-CAPS micro-label/eyebrow (section headers, badges): ``text2xs``,
    /// medium weight, positive tracking. Callers still need to uppercase the
    /// string themselves (`Text(title.uppercased())`) — this only sets the
    /// type treatment, matching the handoff's separation of casing (a content
    /// rule) from tracking (a type-scale rule).
    public static var label: Font { sans(text2xs, weight: weightMedium) }
  }
}
