import Foundation
import SharedModels

/// The urgency engine: a pure, derived score over an ``Action`` (PRD §8.3).
///
/// `urgency = Σ (coefficient × term)`. This first-vertical-slice cut carries a
/// small term set — a single user-set priority coefficient plus one time term
/// (age-from-available) — but the shape (``UrgencyTerm``, ``UrgencyScoring``)
/// is built so later issues can append terms (tags, blocking, planned-date,
/// inbox modifier, inheritance) without reworking callers.
///
/// Urgency is **never stored or synced** (PRD Cornerstone 1): it is
/// recomputed from synced inputs plus `now` on every input-change or time
/// tick. Nothing in this module persists a score.

/// One term's contribution to an action's total urgency: a coefficient
/// (user-configurable) times a magnitude (derived from the action and the
/// clock).
public struct UrgencyTerm: Sendable, Equatable {
  /// Stable, human-readable identifier for this term, surfaced later in the
  /// urgency breakdown UI (PRD §8.3 "show its work").
  public var name: String

  /// The user-configurable weight applied to `magnitude`.
  public var coefficient: Double

  /// The term's raw, unweighted signal (e.g. days-since-available).
  public var magnitude: Double

  public init(name: String, coefficient: Double, magnitude: Double) {
    self.name = name
    self.coefficient = coefficient
    self.magnitude = magnitude
  }

  /// This term's weighted contribution to the total urgency score.
  public var contribution: Double { coefficient * magnitude }
}

/// Something that can derive an ``UrgencyTerm`` for an action at a point in
/// time. New coefficient sources (tags, blocking, planned date, inbox
/// modifier, inheritance) become new conformances, appended to
/// ``UrgencyScorer/terms``, without touching existing terms.
public protocol UrgencyTermProviding: Sendable {
  func term(for action: Action, now: Date) -> UrgencyTerm
}

/// The priority coefficient term (PRD §8.2 "Priority — configurable
/// coefficient"). Priority itself carries no weight (see ``Priority``); the
/// weight lives here, keyed by level, and is user-configurable.
public struct PriorityTerm: UrgencyTermProviding, Sendable, Equatable {
  public var coefficients: [Priority: Double]

  /// Default weights: a monotonically increasing coefficient by level. Tuning
  /// is a design-time concern (PRD §12 T-* open items); these are reasonable
  /// starting values, not locked constants.
  public static let defaultCoefficients: [Priority: Double] = [
    .none: 0, .low: 1, .medium: 3, .high: 6,
  ]

  public init(coefficients: [Priority: Double] = Self.defaultCoefficients) {
    self.coefficients = coefficients
  }

  public func term(for action: Action, now: Date) -> UrgencyTerm {
    UrgencyTerm(name: "priority", coefficient: coefficients[action.priority] ?? 0, magnitude: 1)
  }
}

/// The age-from-available time term (PRD §8.3, resolves Q-AGE).
///
/// Age accrues from the action's available date (its defer date if set, else
/// its creation date). A future-deferred action accrues **zero** age until it
/// becomes available — it does not arrive pre-aged.
public struct AgeTerm: UrgencyTermProviding, Sendable, Equatable {
  /// Weight applied per day of age.
  public var coefficientPerDay: Double

  public static let defaultCoefficientPerDay: Double = 0.1

  public init(coefficientPerDay: Double = Self.defaultCoefficientPerDay) {
    self.coefficientPerDay = coefficientPerDay
  }

  public func term(for action: Action, now: Date) -> UrgencyTerm {
    let availableDate = action.deferDate ?? action.createdAt
    let ageInDays = max(0, now.timeIntervalSince(availableDate)) / 86400
    return UrgencyTerm(name: "age", coefficient: coefficientPerDay, magnitude: ageInDays)
  }
}

/// The urgency scorer: an ordered list of term providers, summed into a total
/// score. The default configuration is this slice's small term set (priority
/// + age); later issues grow the list rather than replacing this type.
public struct UrgencyScorer: Sendable {
  public var termProviders: [any UrgencyTermProviding]

  public init(termProviders: [any UrgencyTermProviding]) { self.termProviders = termProviders }

  /// This slice's term set: a single user-set priority coefficient plus one
  /// time term (age-from-available).
  public static func standard(priority: PriorityTerm = PriorityTerm(), age: AgeTerm = AgeTerm())
    -> UrgencyScorer
  { UrgencyScorer(termProviders: [priority, age]) }

  /// The full, per-term breakdown for `action` at `now` — the trace the
  /// engage detail view will eventually surface (PRD §8.3 "show its work").
  public func terms(for action: Action, now: Date) -> [UrgencyTerm] {
    termProviders.map { $0.term(for: action, now: now) }
  }

  /// The total urgency score for `action` at `now`: the sum of every term's
  /// weighted contribution. Pure — no I/O, no stored/synced state.
  public func score(for action: Action, now: Date) -> Double {
    terms(for: action, now: now).reduce(0) { $0 + $1.contribution }
  }
}

/// Convenience entry point using the slice's default (standard) scorer.
///
/// Pure function of its inputs: `urgency(action, now) -> Double`.
public func urgency(for action: Action, now: Date, scorer: UrgencyScorer = .standard()) -> Double {
  scorer.score(for: action, now: now)
}

extension Sequence where Element == Action {
  /// Actions sorted by descending urgency (highest first), recomputed fresh
  /// from `now` — never a stored order. Ties break by `id` for a stable,
  /// deterministic sort.
  public func sortedByUrgency(now: Date, scorer: UrgencyScorer = .standard()) -> [Action] {
    map { action in (action, scorer.score(for: action, now: now)) }.sorted { lhs, rhs in
      if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
      return lhs.0.id < rhs.0.id
    }.map(\.0)
  }
}
