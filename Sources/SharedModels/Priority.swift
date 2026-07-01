/// An action's priority level (PRD §8.2).
///
/// Priority is one of the urgency-engine's coefficient *sources*: each level
/// maps to a user-configurable coefficient that lives in the tag/coefficient
/// configuration, not here. This type only names the levels; it deliberately
/// carries no weight of its own so the model stays free of tuning constants.
///
/// The raw values are stable wire/storage strings; do not rename them, since
/// they are persisted and synced.
public enum Priority: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  case none
  case low
  case medium
  case high
}
