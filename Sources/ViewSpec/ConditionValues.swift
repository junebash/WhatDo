// The typed operator+value shapes a `Condition` case carries (DO-99 §4.1).
// Kept separate from `Condition` itself so each shape's semantics — and its
// evaluation-time matching logic — are documented next to the type that owns
// them, rather than folded into one giant switch.

import Foundation

/// A set-valued filter condition: "is any of" / "is none of" over a fixed
/// list of values (DO-99 §3.3) — the shape every set-valued field (status,
/// tag, priority, energy, area) shares.
public struct SetMatch<Value: Codable & Equatable & Sendable & Hashable>: Codable, Equatable,
  Sendable, Hashable
{
  public enum Operator: String, Codable, Sendable, Equatable, Hashable {
    case anyOf
    case noneOf
  }

  public var op: Operator
  public var values: [Value]

  public init(op: Operator, values: [Value]) {
    self.op = op
    self.values = values
  }

  /// Matches a candidate that carries **at most one** value for this field
  /// (priority, status, or an optional single-reference field like energy).
  /// A `nil` candidate value (e.g. "no energy assigned") can never satisfy
  /// `.anyOf` — there is nothing to match — but trivially satisfies
  /// `.noneOf`, since the candidate carries none of the listed values by
  /// definition.
  func matches(_ candidateValue: Value?) -> Bool {
    switch op {
    case .anyOf: return candidateValue.map(values.contains) ?? false
    case .noneOf: return candidateValue.map { !values.contains($0) } ?? true
    }
  }

  /// Matches a candidate that carries a **set** of values for this field
  /// (tags): `.anyOf` is satisfied by any overlap, `.noneOf` by no overlap
  /// at all. An empty candidate set (no tags) never overlaps anything, so
  /// it trivially satisfies `.noneOf` and just as trivially fails `.anyOf`
  /// against a non-empty `values` list — there is nothing "absent-but-
  /// matching" about `.anyOf` here, unlike the optional-value overload
  /// above.
  func matches(_ candidateValues: Set<Value>) -> Bool {
    let matchValues = Set(values)
    switch op {
    case .anyOf: return !matchValues.isDisjoint(with: candidateValues)
    case .noneOf: return matchValues.isDisjoint(with: candidateValues)
    }
  }
}

/// A bounded-range filter condition over a `Comparable` scalar (DO-99 §3.3's
/// "Time available" field: ≤ / ≥ / between, values stored in seconds — see
/// ``Condition/timeAvailable(_:)``). Modeled as an enum (operator and its
/// operand(s) together) rather than a struct with an optional pair of
/// bounds, so `.between` structurally always carries exactly two bounds.
public enum RangeMatch<Value: Codable & Equatable & Sendable & Hashable>: Codable, Equatable,
  Sendable, Hashable
{
  case lessThanOrEqual(Value)
  case greaterThanOrEqual(Value)
  case between(Value, Value)
}

extension RangeMatch where Value: Comparable {
  /// `nil` never matches a range condition — an action with no estimate
  /// can't be said to be "≤ 30 min," so it's excluded rather than
  /// vacuously included (DO-99 doesn't specify this; excluding unknown data
  /// from a numeric filter is the conservative, least-surprising default).
  func matches(_ candidateValue: Value?) -> Bool {
    guard let candidateValue else { return false }
    switch self {
    case .lessThanOrEqual(let bound): return candidateValue <= bound
    case .greaterThanOrEqual(let bound): return candidateValue >= bound
    case .between(let lower, let upper): return candidateValue >= lower && candidateValue <= upper
    }
  }
}

/// A relative point-in-time reference a date condition anchors against
/// (DO-99 §4.2 call-out 3 / the DO-38-comment "relative date anchors" forced
/// requirement). `.today`/`.endOfWeek` are resolved against `now` at
/// **evaluation** time, never baked to an absolute `Date` at save time — the
/// mechanism that keeps the seeded Today preset (DO-34) from rotting stale
/// at midnight. `.absolute` is still available for a user who genuinely
/// wants "before March 3rd" rather than a rolling window (DO-99 §4.1 lists
/// it alongside the relative cases); it just isn't what any *seeded* View
/// uses.
public enum DateAnchor: Codable, Equatable, Sendable, Hashable {
  case today
  case endOfWeek
  case absolute(Date)

  /// Resolves to the calendar day this anchor names, at `now`. Always
  /// recomputed — never cached — so `.today` tracks the actual clock (PRD
  /// §8.5's "pure function of inputs + clock" rule, the same discipline
  /// urgency and availability follow).
  func resolvedDay(now: Date, calendar: Calendar) -> Date {
    switch self {
    case .today: return calendar.startOfDay(for: now)
    case .endOfWeek:
      // Week-ends-Sunday is a placeholder convention, not a spec'd value —
      // DO-99's open questions (O-1…O-6) don't cover week start, so this is
      // a judgment call in the same spirit as the urgency engine's T-*
      // tuning placeholders; flag for June if a Monday-first (ISO) week is
      // wanted instead.
      let today = calendar.startOfDay(for: now)
      let weekday = calendar.component(.weekday, from: today)  // 1 = Sunday … 7 = Saturday
      let daysUntilSunday = (8 - weekday) % 7
      return calendar.date(byAdding: .day, value: daysUntilSunday, to: today) ?? today
    case .absolute(let date): return calendar.startOfDay(for: date)
    }
  }
}

/// A date-field filter condition (DO-99 §3.3: Due / Defer / Planned share
/// this operator set). Comparisons are **day-granular**, not instant-
/// granular — mirroring ``UrgencyEngine/PlannedDateTerm``'s UTC-Gregorian
/// day-boundary convention, so "on or before today" means "on today's
/// calendar day or earlier," independent of what time-of-day the stored
/// `Date` carries.
public enum DateMatch: Codable, Equatable, Sendable, Hashable {
  case isBefore(DateAnchor)
  case isOnOrBefore(DateAnchor)
  case isAfter(DateAnchor)
  /// "Due within the next N days" — always a forward-looking window from
  /// `now`; an overdue date does not satisfy this (use `.isOnOrBefore(.today)`
  /// for that).
  case isWithinDays(Int)
  case isSet
  case isNotSet

  /// `nil` satisfies only `.isNotSet`; every other case needs a value to
  /// compare and excludes an unset date.
  func matches(_ candidateValue: Date?, now: Date, calendar: Calendar) -> Bool {
    switch self {
    case .isSet: return candidateValue != nil
    case .isNotSet: return candidateValue == nil
    case .isBefore(let anchor):
      guard let candidateValue else { return false }
      return Self.dayOffset(candidateValue, calendar: calendar)
        < Self.dayOffset(anchor.resolvedDay(now: now, calendar: calendar), calendar: calendar)
    case .isOnOrBefore(let anchor):
      guard let candidateValue else { return false }
      return Self.dayOffset(candidateValue, calendar: calendar)
        <= Self.dayOffset(anchor.resolvedDay(now: now, calendar: calendar), calendar: calendar)
    case .isAfter(let anchor):
      guard let candidateValue else { return false }
      return Self.dayOffset(candidateValue, calendar: calendar)
        > Self.dayOffset(anchor.resolvedDay(now: now, calendar: calendar), calendar: calendar)
    case .isWithinDays(let n):
      guard let candidateValue else { return false }
      let offset =
        Self.dayOffset(candidateValue, calendar: calendar) - Self.dayOffset(now, calendar: calendar)
      return offset >= 0 && offset <= n
    }
  }

  /// A stable integer day index (days since the Unix epoch's day, UTC) —
  /// comparing these instead of raw `Date`s is what makes the matching
  /// day-granular rather than instant-granular.
  private static func dayOffset(_ date: Date, calendar: Calendar) -> Int {
    calendar.dateComponents([.day], from: Date(timeIntervalSince1970: 0), to: date).day ?? 0
  }
}

/// A candidate's derived availability (PRD §8.5) — computed elsewhere (the
/// engage-visibility/blocking work, DO-41/42) and handed to this module as
/// plain data via ``ViewCandidate/availability``. This module only consumes
/// it for the `.availability(_:)` filter condition; it never derives it.
public enum Availability: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  case available
  case blocked
  case deferred
}

/// A cross-module-unambiguous spelling of ``Availability``. The module name
/// `ViewSpec` is shadowed by the same-named ``ViewSpec`` struct, so a caller
/// that also imports a sibling module exporting its own `Availability` (e.g.
/// ``UrgencyEngine``'s availability namespace, as ``ListFeature`` does) cannot
/// write `ViewSpec.Availability` to reach *this* type — that spelling resolves
/// into the struct. This alias gives such call sites an unambiguous name for
/// the candidate-availability enum without forcing the whole module to rename
/// it.
public typealias CandidateAvailability = Availability
