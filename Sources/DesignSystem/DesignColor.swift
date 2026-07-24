import SwiftUI

#if canImport(AppKit)
  import AppKit
#endif

// Color derivation rule (read this before touching any value below):
//
// Every LIGHT value here is copied verbatim from the design handoff's
// `:root` CSS custom properties (`design_reference/WhatDo-macOS-prototype.html`)
// or the hex table in `README.md` — they are not approximations.
//
// The handoff ships **no dark tokens** ("Dark tokens are planned but unbuilt").
// DO-97 requires both appearances, so every DARK value is this module's own,
// documented derivation, using one consistent rule per category rather than
// hand-picked-per-token guesses:
//   - Neutral surfaces/borders/text: standard dark-UI elevation inversion —
//     canvas is the darkest zinc rung, elevated surfaces step one rung
//     lighter, hover/active step lighter again; text inverts the same ramp.
//   - The accent hue and every "hot" semantic color (status fg, urgency ramp,
//     priority, energy, ledger ink) keep their light-mode HUE but move to a
//     lighter rung of that same hue's ramp, since a color tuned for
//     legibility on near-white becomes low-contrast on a near-black canvas.
//     Where two tokens already share a hue in light mode (e.g. Active status
//     and Energy-high are both the emerald `#0e9a5e`), the dark counterpart
//     reuses the identical lightened hex rather than re-deriving it, so the
//     hue relationships the handoff established survive into dark mode too.
//   - Status *background* tints are the derived dark foreground at 16%
//     opacity (composited on ``surface``) instead of a second hand-picked
//     pastel — the fg/bg relationship stays systematic instead of two
//     independently-guessed hexes drifting apart.
// This is design work this module is standing in for, not a lookup — flag it
// for June's review the same way DO-99's preset-editor gap was flagged.

extension Color {
  /// A hex-literal initializer so every token below can be checked against the
  /// design handoff's hex table by eye (`Color(hex: 0x5B6BFF)` reads exactly
  /// like the handoff's `#5b6bff`).
  init(hex: UInt32, opacity: Double = 1) {
    let red = Double((hex >> 16) & 0xFF) / 255
    let green = Double((hex >> 8) & 0xFF) / 255
    let blue = Double(hex & 0xFF) / 255
    self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
  }

  /// A color that resolves to `light` under the light appearance and `dark`
  /// under the dark one, re-evaluated live on every appearance change (system
  /// setting, per-window override, `.preferredColorScheme`) rather than baked
  /// in once at token-construction time — the same guarantee `Color(light:dark:)`
  /// gives on iOS 17+, reimplemented here because this module targets macOS.
  ///
  /// `#if canImport(AppKit)` isolates the one platform-specific line so a
  /// future iOS target (P14/P15) only has to add a `UIColor`-backed branch
  /// here, not touch any of the token definitions that call this.
  static func adaptive(light: Color, dark: Color) -> Color {
    #if canImport(AppKit)
      Color(
        NSColor(name: nil) { appearance in
          appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(dark) : NSColor(light)
        }
      )
    #else
      light
    #endif
  }
}

/// The design handoff's color tokens (`tokens/colors.css` + `tokens/status.css`
/// in the handoff's source project), reproduced as light/dark-adaptive
/// ``Color`` values. Namespaced under ``DesignTokens/Color`` (rather than
/// extending `Color` directly) so autocomplete on `DesignTokens.Color.`
/// enumerates exactly this palette instead of mixing in every system `Color`
/// static member.
extension DesignTokens {
  public enum Color {
    // MARK: Neutral ramp (warm-cool zinc)

    public static let white = SwiftUI.Color(hex: 0xFFFFFF)
    public static let zinc50 = SwiftUI.Color(hex: 0xFAFAFB)
    public static let zinc100 = SwiftUI.Color(hex: 0xF4F4F6)
    public static let zinc150 = SwiftUI.Color(hex: 0xEDEDF0)
    public static let zinc200 = SwiftUI.Color(hex: 0xE4E4E8)
    public static let zinc300 = SwiftUI.Color(hex: 0xD3D3DA)
    public static let zinc400 = SwiftUI.Color(hex: 0xA8A8B3)
    public static let zinc500 = SwiftUI.Color(hex: 0x8A8F98)
    public static let zinc600 = SwiftUI.Color(hex: 0x62636C)
    public static let zinc700 = SwiftUI.Color(hex: 0x44454D)
    public static let zinc800 = SwiftUI.Color(hex: 0x2A2A30)
    public static let zinc900 = SwiftUI.Color(hex: 0x18181B)
    public static let zinc950 = SwiftUI.Color(hex: 0x0E0E10)

    // MARK: Indigo ramp (the one signature hue)

    public static let indigo50 = SwiftUI.Color(hex: 0xF2F3FF)
    public static let indigo100 = SwiftUI.Color(hex: 0xE7E9FF)
    public static let indigo200 = SwiftUI.Color(hex: 0xCDD1FF)
    public static let indigo300 = SwiftUI.Color(hex: 0xA9B0FF)
    public static let indigo400 = SwiftUI.Color(hex: 0x828DFF)
    public static let indigo500 = SwiftUI.Color(hex: 0x5B6BFF)  // accent
    public static let indigo600 = SwiftUI.Color(hex: 0x4A54EB)  // hover (light)
    public static let indigo700 = SwiftUI.Color(hex: 0x3A42C9)  // active/pressed (light)

    // MARK: Surfaces & canvas

    public static let bgApp = SwiftUI.Color.adaptive(light: zinc50, dark: zinc950)
    public static let bgSubtle = SwiftUI.Color.adaptive(light: zinc100, dark: zinc900)
    public static let bgSunken = SwiftUI.Color.adaptive(light: zinc150, dark: zinc800)
    public static let surface = SwiftUI.Color.adaptive(light: white, dark: zinc900)
    public static let surfaceRaised = surface
    public static let surfaceHover = SwiftUI.Color.adaptive(light: zinc100, dark: zinc800)
    public static let surfaceActive = SwiftUI.Color.adaptive(light: zinc150, dark: zinc700)
    public static let scrim = SwiftUI.Color.adaptive(
      light: SwiftUI.Color(hex: 0x18181B, opacity: 0.32),
      dark: SwiftUI.Color(hex: 0x000000, opacity: 0.5)
    )

    // MARK: Borders — these do the heavy lifting; shadows stay subtle

    public static let borderHairline = SwiftUI.Color.adaptive(light: zinc200, dark: zinc800)
    public static let border = SwiftUI.Color.adaptive(light: zinc300, dark: zinc700)
    public static let borderStrong = SwiftUI.Color.adaptive(light: zinc400, dark: zinc600)
    public static let borderAccent = SwiftUI.Color.adaptive(light: indigo400, dark: indigo400)

    // MARK: Text

    public static let textPrimary = SwiftUI.Color.adaptive(light: zinc900, dark: zinc50)
    public static let textSecondary = SwiftUI.Color.adaptive(light: zinc600, dark: zinc300)
    public static let textTertiary = SwiftUI.Color.adaptive(light: zinc500, dark: zinc400)
    public static let textFaint = SwiftUI.Color.adaptive(light: zinc400, dark: zinc600)
    public static let textOnAccent = SwiftUI.Color.white
    public static let textAccent = SwiftUI.Color.adaptive(light: indigo600, dark: indigo400)

    // MARK: Accent

    public static let accent = SwiftUI.Color.adaptive(light: indigo500, dark: indigo500)
    public static let accentHover = SwiftUI.Color.adaptive(light: indigo600, dark: indigo400)
    public static let accentActive = SwiftUI.Color.adaptive(light: indigo700, dark: indigo300)
    public static let accentTint = SwiftUI.Color.adaptive(
      light: indigo100,
      dark: indigo500.opacity(0.24)
    )
    public static let accentTintFaint = SwiftUI.Color.adaptive(
      light: indigo50,
      dark: indigo500.opacity(0.12)
    )
    public static let accentContrast = SwiftUI.Color.white

    // MARK: Focus ring

    public static let focusRing = SwiftUI.Color.adaptive(
      light: SwiftUI.Color(hex: 0x5B6BFF, opacity: 0.45),
      dark: SwiftUI.Color(hex: 0x828DFF, opacity: 0.55)
    )
    public static let focusRingWidth: CGFloat = 3

    // MARK: Ledger / trace semantics — see ``UrgencyHeat`` for the total's heat
    // color; these three are the neutral trace-line inks (PRD §8.3 "show its
    // work"; the handoff's `--ledger-*` tokens).

    /// A term that BUILDS urgency: strong ink, never a heat color (only the
    /// running total takes heat — see the module doc and ``UrgencyHeat``).
    public static let ledgerAdd = SwiftUI.Color.adaptive(light: zinc900, dark: zinc50)
    /// A term that EASES urgency off: quiet gray, same non-heat rule as above.
    public static let ledgerReduce = SwiftUI.Color.adaptive(light: zinc500, dark: zinc400)
    /// Ruled/subtotal divider lines within the ledger.
    public static let ledgerRule = SwiftUI.Color.adaptive(light: zinc300, dark: zinc700)
    /// Fallback total color when no heat has been computed yet; real totals
    /// use ``UrgencyHeat/color``.
    public static let ledgerTotalFallback = SwiftUI.Color.adaptive(
      light: indigo600,
      dark: indigo400
    )
  }
}
