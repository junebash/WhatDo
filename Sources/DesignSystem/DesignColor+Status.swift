import SwiftUI

// Status fg/bg pairs and the urgency heat ramp are the handoff's `tokens/status.css`
// concern — kept in a separate file from the neutral/accent palette
// (`DesignColor.swift`) even though both extend the same ``DesignTokens/Color``
// namespace, matching the handoff's own file split.
//
// See `DesignColor.swift`'s header for the dark-derivation rule this file
// follows: each dark foreground is the same hue lightened toward its "400
// rung," and each dark background is that same dark foreground at 16% opacity
// rather than an independently hand-picked pastel. Three hues are
// deliberately reused verbatim across categories because the handoff itself
// reuses them: emerald (Active status / Energy-high), amber (Triage-adjacent
// urgency-med / priority-med / energy-med), and the crit red (priority-high).

extension DesignTokens.Color {
  // MARK: Status categories (Action / Project / Area lifecycles)

  public static let triageFg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xB5710C),
    dark: SwiftUI.Color(hex: 0xE3A53F)
  )
  public static let triageBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xFAF1DD),
    dark: SwiftUI.Color(hex: 0xE3A53F, opacity: 0.16)
  )

  public static let backlogFg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0x6B6F78),
    dark: zinc400
  )
  public static let backlogBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xF1F1F3),
    dark: zinc400.opacity(0.16)
  )

  public static let todoFg = SwiftUI.Color.adaptive(light: indigo600, dark: indigo400)
  public static let todoBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xECEDFF),
    dark: indigo400.opacity(0.16)
  )

  public static let activeFg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0x0E9A5E),
    dark: SwiftUI.Color(hex: 0x34C281)
  )
  public static let activeBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xE2F5EC),
    dark: SwiftUI.Color(hex: 0x34C281, opacity: 0.16)
  )

  public static let holdFg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0x7C8694),
    dark: SwiftUI.Color(hex: 0xA3ACB8)
  )
  public static let holdBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xEFF1F4),
    dark: SwiftUI.Color(hex: 0xA3ACB8, opacity: 0.16)
  )

  public static let doneFg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0x3E8E43),
    dark: SwiftUI.Color(hex: 0x5CBD62)
  )
  public static let doneBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xEBF4EC),
    dark: SwiftUI.Color(hex: 0x5CBD62, opacity: 0.16)
  )

  public static let cancelledFg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xB84B5E),
    dark: SwiftUI.Color(hex: 0xE0748A)
  )
  public static let cancelledBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xFAECEF),
    dark: SwiftUI.Color(hex: 0xE0748A, opacity: 0.16)
  )

  public static let retiredFg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0x837398),
    dark: SwiftUI.Color(hex: 0xAB9BC4)
  )
  public static let retiredBg = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xF2EEF8),
    dark: SwiftUI.Color(hex: 0xAB9BC4, opacity: 0.16)
  )

  // MARK: Urgency heat ramp (cool → hot) — the engine's temperature; see
  // ``UrgencyHeat`` for the semantic type that wraps these.

  public static let urgencyNone = SwiftUI.Color.adaptive(light: zinc400, dark: zinc500)
  public static let urgencyLow = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0x8A8F98),
    dark: zinc400
  )
  public static let urgencyMed = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xD9A21B),
    dark: SwiftUI.Color(hex: 0xF0B93F)
  )
  public static let urgencyHigh = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xE07B1A),
    dark: SwiftUI.Color(hex: 0xF2954A)
  )
  public static let urgencyCrit = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xE5484D),
    dark: SwiftUI.Color(hex: 0xF2727A)
  )

  // MARK: Priority flags (ascending bars, not triangles)

  public static let prioHigh = urgencyCrit  // identical red hue in the handoff (`#e5484d` both)
  public static let prioMed = SwiftUI.Color.adaptive(
    light: SwiftUI.Color(hex: 0xE0930F),
    dark: SwiftUI.Color(hex: 0xF2AB4A)
  )
  public static let prioLow = urgencyLow  // identical gray hue in the handoff (`#8a8f98` both)

  // MARK: Energy (3 equal bars, distinct from priority's ascending bars)

  public static let energyHigh = activeFg  // identical emerald hue in the handoff (`#0e9a5e` both)
  public static let energyMed = urgencyMed  // identical amber hue in the handoff (`#d9a21b` both)
  public static let energyLow = urgencyLow  // identical gray hue in the handoff (`#8a8f98` both)
}
