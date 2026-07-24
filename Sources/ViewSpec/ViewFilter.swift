import Foundation

/// A composable predicate over a flat list of ``Condition`` rows, combined
/// by a single top-level match-any/match-all choice (DO-99 §4.1/§4.2
/// call-out 2b). This is deliberately **one level** of boolean composition
/// — OR-of-conditions or AND-of-conditions, never arbitrary nested groups
/// (DO-99 §3.3/O-4 defers that to v1.x) — because that is exactly what the
/// seeded Today preset (DO-34) needs and no more: `planned ≤ today OR due ≤
/// today OR top-urgency(N)` cannot be expressed by a bare AND-only
/// `[Condition]`, which is why a flat AND-builder was rejected as the
/// model's shape.
public struct ViewFilter: Codable, Equatable, Sendable, Hashable {
  public enum Match: String, Codable, Sendable, Equatable, Hashable {
    case all
    case any
  }

  public var match: Match
  public var conditions: [Condition]

  public init(match: Match = .all, conditions: [Condition] = []) {
    self.match = match
    self.conditions = conditions
  }

  /// Whether `candidate` satisfies this filter (DO-99 §3.3's empty-filter
  /// semantics): match-all with zero conditions is *everything* (an absent
  /// filter excludes nothing); match-any with zero conditions is *nothing*
  /// (there is no condition to satisfy, so nothing can). `rankSets` supplies
  /// the pre-resolved membership sets for any ``Condition/topUrgency(count:)``
  /// rows — see ``evaluate(view:candidates:scores:now:visibility:)`` for how
  /// those are computed before this method is ever called.
  func matches<Candidate: ViewCandidate>(
    _ candidate: Candidate,
    rankSets: [Int: Set<Candidate.ID>],
    now: Date,
    calendar: Calendar
  ) -> Bool {
    switch match {
    case .all:
      // An `.unknown` condition is "skipped in evaluation" (DO-99 §3.7), not
      // a veto: partitioned out before the combinator runs, so `allSatisfy`
      // only ever judges conditions this build actually understands. If that
      // leaves nothing (every condition present is unknown), the result
      // falls back to the same "admits everything" the doc's empty-filter
      // semantics already specify — never to "admits nothing," which is what
      // running `allSatisfy` over the raw list (where `.unknown` always
      // fails) used to produce.
      let known = conditions.filter { if case .unknown = $0 { return false } else { return true } }
      return known.allSatisfy {
        Self.matches($0, candidate: candidate, rankSets: rankSets, now: now, calendar: calendar)
      }
    case .any:
      // No partition needed here: `.unknown` already evaluates to `false`
      // (never matches), so leaving it in the union costs nothing — an
      // OR that would otherwise be satisfied by a known sibling still is.
      guard !conditions.isEmpty else { return false }
      return conditions.contains {
        Self.matches($0, candidate: candidate, rankSets: rankSets, now: now, calendar: calendar)
      }
    }
  }

  /// One condition row's verdict for `candidate`. `.unknown` never matches
  /// — a condition this build can't interpret is "ignored on this device"
  /// (DO-99 §3.7), never treated as vacuously true/false in a way that could
  /// silently widen or narrow results.
  private static func matches<Candidate: ViewCandidate>(
    _ condition: Condition,
    candidate: Candidate,
    rankSets: [Int: Set<Candidate.ID>],
    now: Date,
    calendar: Calendar
  ) -> Bool {
    switch condition {
    case .status(let match): return match.matches(candidate.status)
    case .tag(let match): return match.matches(candidate.tagIDs)
    case .priority(let match): return match.matches(candidate.priority)
    case .energy(let match): return match.matches(candidate.energyID)
    case .area(let match): return match.matches(candidate.areaID)
    case .timeAvailable(let match): return match.matches(candidate.timeAvailable)
    case .due(let match): return match.matches(candidate.dueDate, now: now, calendar: calendar)
    case .deferred(let match):
      return match.matches(candidate.deferDate, now: now, calendar: calendar)
    case .planned(let match):
      return match.matches(candidate.plannedDate, now: now, calendar: calendar)
    case .availability(let match): return candidate.availability == match
    case .topUrgency(let count): return rankSets[count]?.contains(candidate.id) ?? false
    case .unknown: return false
    }
  }
}
