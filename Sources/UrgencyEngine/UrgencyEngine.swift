import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// The urgency engine: a pure, derived score over an ``Action`` (PRD §8.3).
///
/// `urgency = Σ (coefficient × term)`. This first-vertical-slice cut carried a
/// small term set — a single user-set priority coefficient plus one time term
/// (age-from-available) — but the shape (``UrgencyTerm``, ``UrgencyScoring``)
/// was built so later issues could append terms without reworking callers;
/// P9 does exactly that, adding due-date proximity (DO-49), planned-date
/// (DO-48), the inbox/Triage modifier (DO-44), and specific-node inheritance
/// (DO-45).
///
/// Urgency is **never stored or synced** (PRD Cornerstone 1): it is
/// recomputed from synced inputs plus `now` on every input-change or time
/// tick. Nothing in this module persists a score.

/// One term's contribution to an action's total urgency: a coefficient
/// (user-configurable) times a magnitude (derived from the action and the
/// clock).
public struct UrgencyTerm: Sendable, Equatable {
  /// Stable, human-readable identifier for this term, surfaced later in the
  /// urgency breakdown UI (PRD §8.3 "show its work"). Constant per term type
  /// (e.g. "priority", "due") — dynamic, per-instance prose lives in
  /// ``detail``.
  public var name: String

  /// The user-configurable weight applied to `magnitude`.
  public var coefficient: Double

  /// The term's raw, unweighted signal (e.g. days-since-available).
  public var magnitude: Double

  /// Human-readable trace of *this instance's* magnitude — the text an
  /// engage detail view surfaces under this term (PRD §8.3 "show its work" /
  /// Q-BREAK), e.g. `"due in 3 days"`, `"available 12 days ago"`,
  /// `"inherited from area Health (+3.0)"`. Unlike `name`, this varies per
  /// action/clock reading, which is why it is a plain `String` rather than
  /// something the UI could derive from `name` alone.
  public var detail: String

  public init(name: String, coefficient: Double, magnitude: Double, detail: String) {
    self.name = name
    self.coefficient = coefficient
    self.magnitude = magnitude
    self.detail = detail
  }

  /// This term's weighted contribution to the total urgency score.
  public var contribution: Double { coefficient * magnitude }
}

/// Everything a term provider may need to score one action: the action
/// itself, plus (optionally) its resolved ancestor chain for terms that
/// inherit from containers (DO-45's ``InheritanceTerm``).
///
/// Most terms only ever look at `action` — the ancestor maps default empty,
/// so `UrgencyContext(action:)` is all a caller without chain data needs to
/// provide, and every non-inheritance term behaves identically whether or not
/// the maps are populated.
public struct UrgencyContext: Sendable, Equatable {
  /// The action being scored.
  public var action: Action

  /// Every live area, keyed by id, that ``InheritanceTerm`` may need while
  /// walking `action`'s containment chain (PRD §8.3 "specific-node
  /// coefficients"). Left empty by callers that have not wired chain
  /// resolution — the inheritance term then contributes nothing, never
  /// crashes.
  public var areasByID: [EntityID<Area>: Area]

  /// Every live project, keyed by id — the project analogue of
  /// ``areasByID``.
  public var projectsByID: [EntityID<Project>: Project]

  public init(
    action: Action, areasByID: [EntityID<Area>: Area] = [:],
    projectsByID: [EntityID<Project>: Project] = [:]
  ) {
    self.action = action
    self.areasByID = areasByID
    self.projectsByID = projectsByID
  }
}

/// Something that can derive an ``UrgencyTerm`` for an action at a point in
/// time. New coefficient sources become new conformances, appended to
/// ``UrgencyScorer/termProviders``, without touching existing terms.
public protocol UrgencyTermProviding: Sendable {
  func term(for context: UrgencyContext, now: Date) -> UrgencyTerm
}

extension UrgencyTermProviding {
  /// Convenience for terms (and their tests) that never need the ancestor
  /// maps — the overwhelming majority. Wraps `action` in a bare
  /// ``UrgencyContext`` and defers to the protocol requirement, so callers
  /// with only an `Action` in hand (no resolved chain) don't have to
  /// construct a context by hand.
  public func term(for action: Action, now: Date) -> UrgencyTerm {
    term(for: UrgencyContext(action: action), now: now)
  }
}

/// Pluralizes a day-count for breakdown text (`"1 day"` vs. `"3 days"`).
/// Shared by every term that reports a day-count in its trace.
func dayNoun(_ count: Int) -> String { count == 1 ? "day" : "days" }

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

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    let priority = context.action.priority
    return UrgencyTerm(
      name: "priority", coefficient: coefficients[priority] ?? 0, magnitude: 1,
      detail: "priority: \(priority.rawValue)")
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

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    let action = context.action
    let availableDate = action.deferDate ?? action.createdAt
    let ageInDays = max(0, now.timeIntervalSince(availableDate)) / 86400
    let roundedDays = Int(ageInDays.rounded())
    // "available N days ago," never "created N days ago" (PRD §8.3) — the
    // trace must read from the available date even when a defer date pushed
    // it later than creation.
    return UrgencyTerm(
      name: "age", coefficient: coefficientPerDay, magnitude: ageInDays,
      detail: "available \(roundedDays) \(dayNoun(roundedDays)) ago")
  }
}

/// The due-date proximity term (PRD §8.3, DO-49).
///
/// `Action.dueDate` is a hard deadline; this term converts "how close is it"
/// into urgency. The curve is deliberately simple and monotonic: magnitude is
/// flat zero while the due date sits more than `horizonDays` out, then rises
/// linearly as `now` approaches it, reaching `horizonDays` worth of magnitude
/// exactly on the due date, and keeps rising — uncapped, unlike the
/// planned-date term — the longer it sits overdue, so a badly overdue action
/// never quietly plateaus.
///
/// `defaultCoefficient` and `defaultHorizonDays` are placeholder tuning
/// constants (PRD §11 T-DUE open item): reasonable starting values, not
/// locked ones — DO-104 tunes them against real usage.
public struct DueDateTerm: UrgencyTermProviding, Sendable, Equatable {
  /// The user-configurable weight applied to the proximity curve.
  public var coefficient: Double

  /// How many days out the ramp begins; flat zero beyond this.
  public var horizonDays: Double

  /// T-DUE placeholder.
  public static let defaultCoefficient: Double = 0.5

  /// T-DUE placeholder: the ramp begins two weeks before the due date.
  public static let defaultHorizonDays: Double = 14

  public init(
    coefficient: Double = Self.defaultCoefficient, horizonDays: Double = Self.defaultHorizonDays
  ) {
    self.coefficient = coefficient
    self.horizonDays = horizonDays
  }

  public func term(for context: UrgencyContext, now: Date) -> UrgencyTerm {
    guard let dueDate = context.action.dueDate else {
      return UrgencyTerm(name: "due", coefficient: coefficient, magnitude: 0, detail: "no due date")
    }

    let daysUntilDue = dueDate.timeIntervalSince(now) / 86400
    // Zero beyond the horizon; ramps up to `horizonDays` at the due date
    // itself, then keeps climbing 1-for-1 with every day overdue.
    let magnitude = max(0, horizonDays - daysUntilDue)

    let roundedDays = Int(daysUntilDue.rounded())
    let detail: String
    if roundedDays > 0 {
      detail = "due in \(roundedDays) \(dayNoun(roundedDays))"
    } else if roundedDays == 0 {
      detail = "due today"
    } else {
      let overdueDays = -roundedDays
      detail = "overdue by \(overdueDays) \(dayNoun(overdueDays))"
    }

    return UrgencyTerm(name: "due", coefficient: coefficient, magnitude: magnitude, detail: detail)
  }
}

/// The urgency scorer: an ordered list of term providers, summed into a total
/// score. The default configuration is ``standard(priority:age:due:)`` —
/// later issues grow its parameter list rather than replacing the type.
public struct UrgencyScorer: Sendable {
  public var termProviders: [any UrgencyTermProviding]

  public init(termProviders: [any UrgencyTermProviding]) { self.termProviders = termProviders }

  /// The full landed term set: priority, age-from-available, and due-date
  /// proximity (DO-49). Each parameter defaults to that term's own defaults,
  /// so callers only override the coefficients they're tuning.
  public static func standard(
    priority: PriorityTerm = PriorityTerm(), age: AgeTerm = AgeTerm(),
    due: DueDateTerm = DueDateTerm()
  ) -> UrgencyScorer { UrgencyScorer(termProviders: [priority, age, due]) }

  /// The full, per-term breakdown for `context` at `now` — the trace the
  /// engage detail view will eventually surface (PRD §8.3 "show its work").
  public func terms(for context: UrgencyContext, now: Date) -> [UrgencyTerm] {
    termProviders.map { $0.term(for: context, now: now) }
  }

  /// Convenience for callers with only an `Action` in hand (no resolved
  /// ancestor chain) — see ``UrgencyContext``.
  public func terms(for action: Action, now: Date) -> [UrgencyTerm] {
    terms(for: UrgencyContext(action: action), now: now)
  }

  /// The total urgency score for `context` at `now`: the sum of every term's
  /// weighted contribution. Pure — no I/O, no stored/synced state.
  public func score(for context: UrgencyContext, now: Date) -> Double {
    terms(for: context, now: now).reduce(0) { $0 + $1.contribution }
  }

  /// Convenience for callers with only an `Action` in hand — see
  /// ``UrgencyContext``.
  public func score(for action: Action, now: Date) -> Double {
    score(for: UrgencyContext(action: action), now: now)
  }
}

/// Convenience entry point using the slice's default (standard) scorer.
///
/// Pure function of its inputs: `urgency(action, now) -> Double`.
public func urgency(for action: Action, now: Date, scorer: UrgencyScorer = .standard()) -> Double {
  scorer.score(for: action, now: now)
}

/// ``urgency(for:now:scorer:)`` for callers that have a resolved
/// ``UrgencyContext`` (e.g. once inheritance chain resolution is wired up).
public func urgency(for context: UrgencyContext, now: Date, scorer: UrgencyScorer = .standard())
  -> Double
{ scorer.score(for: context, now: now) }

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
