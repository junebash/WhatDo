import SharedModels
import SwiftUI

/// The three energy levels ``EnergyMeter`` renders (README.md: "Energy… 3
/// equal bars, distinct from priority's ascending bars").
///
/// This is a **presentation-only** enum. Unlike ``StatusStyle`` (which maps
/// three genuinely closed domain enums one case at a time), the domain type
/// behind energy — ``SharedModels/EnergyOption`` (DO-52) — is not closed: it
/// is a user-configurable, reorderable, arbitrary-length set with no
/// intrinsic "which of three levels is this" identity. So there is no
/// exhaustive switch to write here, only a best-effort projection down to
/// three visual buckets.
public enum EnergyLevel: CaseIterable, Sendable, Equatable, Hashable {
  case low
  case medium
  case high

  public var color: Color {
    switch self {
    case .low: DesignTokens.Color.energyLow
    case .medium: DesignTokens.Color.energyMed
    case .high: DesignTokens.Color.energyHigh
    }
  }

  public var label: String {
    switch self {
    case .low: "Low"
    case .medium: "Medium"
    case .high: "High"
    }
  }

  /// How many of ``EnergyMeter``'s three equal bars are filled at this level.
  var filledBarCount: Int {
    switch self {
    case .low: 1
    case .medium: 2
    case .high: 3
    }
  }
}

extension EnergyLevel {
  /// A provisional mapping from a domain ``SharedModels/EnergyOption`` to
  /// this presentation-only three-level enum, matched by the well-known
  /// default option names ("High"/"Medium"/"Low", case-insensitively) that
  /// DO-52's seeded set ships with. Anything else — a renamed or custom
  /// option — falls back to ``medium``, since the meter has only three visual
  /// levels regardless of how many options the user has actually configured.
  ///
  /// No call site consumes this yet (parity with `LucideIcon`'s
  /// not-yet-wired state) — this is deliberately the simplest mapping that
  /// could plausibly be right, not a general solution. The real first
  /// consumer (an inspector or list row rendering an action's assigned
  /// energy) should revisit this once it exists: a rank-relative mapping
  /// (bucketing by an option's position among ``SharedMutations/WorldState/liveEnergyOptions``,
  /// divided into terciles) would generalize better to a user's actual,
  /// possibly-renamed, possibly-not-three-way configuration than matching on
  /// name — flagged as a discovered issue in this ticket's completion report.
  public init(_ option: EnergyOption) {
    switch option.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "high": self = .high
    case "low": self = .low
    default: self = .medium
    }
  }
}
