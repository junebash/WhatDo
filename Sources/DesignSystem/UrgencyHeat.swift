import SwiftUI

/// The urgency heat ramp (README.md: "Urgency owns saturation... a cool→hot
/// heat ramp"). This is the *only* semantic color axis in the app — hotter
/// always means more urgent, and the ledger's per-term trace lines
/// deliberately stay neutral so nothing competes with it (see
/// ``DesignTokens/Color/ledgerAdd``).
public enum UrgencyHeat: CaseIterable, Sendable, Equatable, Hashable {
  case none
  case low
  case med
  case high
  case crit

  public var color: Color {
    switch self {
    case .none: DesignTokens.Color.urgencyNone
    case .low: DesignTokens.Color.urgencyLow
    case .med: DesignTokens.Color.urgencyMed
    case .high: DesignTokens.Color.urgencyHigh
    case .crit: DesignTokens.Color.urgencyCrit
    }
  }
}

extension UrgencyHeat {
  /// A **provisional** score→heat bucketing for call sites that need to
  /// render an ``UrgencyScore`` before they have their own coefficient-aware
  /// thresholds.
  ///
  /// The handoff specifies the heat ramp's *colors*, not the score
  /// *breakpoints* that select among them — those depend on the user's
  /// tuned coefficients (PRD §8.3), which is DO-104's real-data tuning gate,
  /// explicitly excluded from this automated push. The cutoffs below are
  /// eyeballed against ``UrgencyEngine``'s current default coefficients
  /// (`PriorityTerm.defaultCoefficients`: high = 6, `AgeTerm`: 0.1/day) so a
  /// fresh high-priority action lands in `.med` and a few days of accrued age
  /// pushes it toward `.high` — a reasonable *default*, not a tuned one.
  /// Replace this bucketing wherever a real coefficient-aware threshold
  /// becomes available (flagged as a discovered issue in this ticket's
  /// completion report).
  public init(provisionalScore score: Double) {
    switch score {
    case ..<1: self = .none
    case 1..<5: self = .low
    case 5..<15: self = .med
    case 15..<30: self = .high
    default: self = .crit
    }
  }
}
