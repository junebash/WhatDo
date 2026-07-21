import SwiftUI

/// The three energy levels ``EnergyMeter`` renders (README.md: "Energy… 3
/// equal bars, distinct from priority's ascending bars").
///
/// This is a **presentation-only** enum, not a mapping from a domain type:
/// unlike ``Priority`` (already a real ``SharedModels`` field) energy is not
/// yet a field on ``SharedModels/Action`` — PRD DO-52 specs it as its own
/// configurable, reorderable entity (like Tags), still unbuilt. Once DO-52
/// lands, add an `EnergyLevel.init(_:)` mapping here the same way
/// ``StatusStyle`` maps the three status-category enums, rather than
/// reworking ``EnergyMeter`` — flagged as a discovered issue in this ticket's
/// completion report.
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
