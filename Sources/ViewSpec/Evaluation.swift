import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// The engage-visibility gate every engage View defers to before applying
/// its own filter (PRD §8.5: status + container-chain eligibility). This
/// module only defines the seam — a plain closure type, not an
/// implementation — so ``evaluate(view:candidates:scores:now:visibility:)``
/// can be exercised and tested end-to-end (DO-34) before the real predicate
/// (DO-41/42: container-chain + `status == .toDo` gating) exists. The
/// default admits everything, which also happens to be the *correct*
/// permanent choice for a Planning View, which intentionally does not apply
/// the engage gate (PRD §8.5: "A View may opt to show blocked or deferred
/// items").
public typealias EngageVisibilityPredicate<Candidate: ViewCandidate> = @Sendable (Candidate, Date)
  -> Bool

/// One partition of a ``ViewResult`` (DO-99 §3.3's grouping axis).
public struct Group<Candidate: ViewCandidate>: Sendable, Equatable {
  public var key: GroupKey
  public var candidates: [Candidate]

  public init(key: GroupKey, candidates: [Candidate]) {
    self.key = key
    self.candidates = candidates
  }
}

/// The bucket a candidate was sorted into by ``Grouping``. Carries the
/// grouping field's resolved value so a caller can render a section header
/// (e.g. look up the ``area(_:)`` id's title) without re-deriving it.
public enum GroupKey: Equatable, Sendable, Hashable {
  case none
  case area(EntityID<Area>?)
  case project(EntityID<Project>?)
  case priority(Priority)
  case energy(EntityID<EnergyOption>?)
  case due(DueBucket)
  /// `nil` is the "no tags" bucket. A candidate with more than one tag
  /// appears in more than one `.tag` group — the same "cuts across
  /// projects" semantics a GTD context list has (mirroring how
  /// `SharedModels/TagMembership` already treats tag membership as a set,
  /// not a single field) — so group cardinalities are **not** guaranteed to
  /// sum to the pre-group candidate count when `grouping == .tag`.
  case tag(EntityID<Tag>?)
}

/// The bucket ``Grouping/due`` sorts a candidate's due date into, relative
/// to `now`. Overdue collapses into `.today` — surfaced immediately, the
/// same "never quietly plateaus" instinct behind
/// ``UrgencyEngine/DueDateTerm``'s uncapped overdue ramp.
public enum DueBucket: Equatable, Sendable, Hashable, CaseIterable {
  case today
  case thisWeek
  case later
  case none
}

/// The ordered/grouped product of ``evaluate(view:candidates:scores:now:visibility:)``.
public struct ViewResult<Candidate: ViewCandidate>: Sendable, Equatable {
  public var groups: [Group<Candidate>]

  /// How many candidates satisfied the filter, **before** ``ResultLimit``
  /// trimmed the result — the numerator a "Showing N of M" footer (DO-99
  /// §3.3) needs; `M` is simply the length of the `candidates` array the
  /// caller passed to `evaluate`.
  public var matchedCount: Int

  public init(groups: [Group<Candidate>], matchedCount: Int) {
    self.groups = groups
    self.matchedCount = matchedCount
  }

  /// Every group's candidates, concatenated in group order — the flat
  /// sequence a ranked-list (non-grouped, or `grouping == .none`)
  /// presentation renders directly.
  public var flattened: [Candidate] { groups.flatMap(\.candidates) }
}

/// Evaluates `view` against `candidates`, producing an ordered, grouped
/// result (DO-38's "Done when"). Pure: the only inputs are the four
/// parameters, and no candidate is mutated.
///
/// Evaluation is **two-pass**, not a single streaming filter (DO-99 §4.2
/// call-out 1), because ``Condition/topUrgency(count:)`` is a rank-relative
/// membership rule that can only be answered once every candidate in the
/// base pool has a score:
///
/// 1. **Base pool** — gate `candidates` by `visibility`, with `view
///    .includeInbox` able to re-admit Triage items the gate excludes (see
///    ``EngageVisibilityPredicate``'s doc comment for why that specific
///    override lives here and not in the predicate itself).
/// 2. **Score** — `scores` is supplied by the caller (this module has no
///    ``UrgencyEngine`` dependency); every base-pool candidate without an
///    entry is treated as scoring `0`.
/// 3. **Resolve rank** — compute the top-`N` id set, per distinct `N`
///    referenced by a `topUrgency` condition, ranked over the *base pool*
///    (not the post-filter set — see the method's PRD §8.6 union
///    reasoning in `ViewFilter.matches`'s call site below).
/// 4. **Filter** — `view.filter` over the base pool, with rank conditions
///    now resolvable.
/// 5. **Sort** — `view.sort`.
/// 6. **Limit** — `view.limit`.
/// 7. **Group** — `view.grouping`.
public func evaluate<Candidate: ViewCandidate>(
  view: ViewSpec,
  candidates: [Candidate],
  scores: [Candidate.ID: Double],
  now: Date,
  visibility: EngageVisibilityPredicate<Candidate> = { _, _ in true }
) -> ViewResult<Candidate> {
  let calendar = viewSpecUTCCalendar

  let basePool = candidates.filter { candidate in
    visibility(candidate, now) || (view.includeInbox && candidate.status == .triage)
  }

  let rankSets = resolveRankSets(conditions: view.filter.conditions, pool: basePool, scores: scores)

  let filtered = basePool.filter {
    view.filter.matches($0, rankSets: rankSets, now: now, calendar: calendar)
  }

  let sorted = sortCandidates(filtered, by: view.sort, scores: scores)
  let limited = applyLimit(sorted, limit: view.limit)
  let groups = groupCandidates(limited, by: view.grouping, now: now, calendar: calendar)

  return ViewResult(groups: groups, matchedCount: filtered.count)
}

/// A fixed UTC Gregorian calendar, deliberately independent of the host's
/// local time zone — mirrors ``UrgencyEngine/PlannedDateTerm``'s identical
/// convention, so "on or before today" is a deterministic function of the
/// stored `Date` alone, not of which device/timezone evaluates it.
let viewSpecUTCCalendar: Calendar = {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current
  return calendar
}()

/// The top-`N` candidate id set for every distinct `N` a `topUrgency`
/// condition references, ranked over `pool` by descending score. Ties break
/// by `pool`'s own relative order (`sorted(by:)` is a stable sort), so a
/// deterministic ranking only requires the caller to pass a deterministically
/// ordered `pool` — no `Comparable` requirement on `Candidate.ID`.
private func resolveRankSets<Candidate: ViewCandidate>(
  conditions: [Condition],
  pool: [Candidate],
  scores: [Candidate.ID: Double]
) -> [Int: Set<Candidate.ID>] {
  let counts = Set(
    conditions.compactMap { condition -> Int? in
      guard case .topUrgency(let count) = condition else { return nil }
      return count
    }
  )
  guard !counts.isEmpty else { return [:] }

  let ranked = pool.sorted { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) }
  return Dictionary(
    uniqueKeysWithValues: counts.map { count in (count, Set(ranked.prefix(max(0, count)).map(\.id)))
    }
  )
}

/// Sorts `candidates` by `spec`. Both directions reuse one ascending
/// comparator — descending is produced by swapping the comparator's
/// argument order, not by sorting ascending then reversing the array, since
/// reversing would also flip tied elements' relative order; swapping
/// arguments keeps `sorted(by:)`'s stability meaning "ties keep their
/// original relative order" regardless of direction.
private func sortCandidates<Candidate: ViewCandidate>(
  _ candidates: [Candidate],
  by spec: SortSpec,
  scores: [Candidate.ID: Double]
) -> [Candidate] {
  switch spec.direction {
  case .ascending:
    return candidates.sorted { isOrderedBefore($0, $1, field: spec.field, scores: scores) }
  case .descending:
    return candidates.sorted { isOrderedBefore($1, $0, field: spec.field, scores: scores) }
  }
}

private func isOrderedBefore<Candidate: ViewCandidate>(
  _ lhs: Candidate,
  _ rhs: Candidate,
  field: SortSpec.Field,
  scores: [Candidate.ID: Double]
) -> Bool {
  switch field {
  case .urgency: return (scores[lhs.id] ?? 0) < (scores[rhs.id] ?? 0)
  case .dueDate: return (lhs.dueDate ?? .distantFuture) < (rhs.dueDate ?? .distantFuture)
  case .plannedDate:
    return (lhs.plannedDate ?? .distantFuture) < (rhs.plannedDate ?? .distantFuture)
  case .title: return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
  case .dateAdded: return lhs.createdAt < rhs.createdAt
  }
}

private func applyLimit<Candidate: ViewCandidate>(
  _ candidates: [Candidate],
  limit: ResultLimit
) -> [Candidate] {
  switch limit {
  case .all: return candidates
  case .top(let count): return Array(candidates.prefix(max(0, count)))
  }
}

/// Partitions `candidates` into ``Group``s, preserving each candidate's
/// relative order from `candidates` within its group (so grouping never
/// undoes the prior sort step) and ordering the groups themselves by first
/// appearance. Group-header ordering conventions (e.g. "Today" before
/// "Later," high priority before low) are a presentation concern the P12
/// engage UI can layer on by re-sorting the returned `[Group]` — not baked
/// in here, since `.area`/`.project`/`.tag` groups have no intrinsic order
/// this module could derive without entity metadata (titles, sort indices)
/// it deliberately doesn't depend on.
private func groupCandidates<Candidate: ViewCandidate>(
  _ candidates: [Candidate],
  by grouping: Grouping,
  now: Date,
  calendar: Calendar
) -> [Group<Candidate>] {
  guard !candidates.isEmpty else { return [] }

  switch grouping {
  case .none: return [Group(key: .none, candidates: candidates)]
  case .tag: return bucket(candidates, keysFor: tagGroupKeys)
  default:
    return bucket(candidates) { candidate in
      [singleGroupKey(for: candidate, grouping: grouping, now: now, calendar: calendar)]
    }
  }
}

/// A candidate's tag groups: one key per tag it carries, or `[.tag(nil)]`
/// for the "no tags" bucket. A candidate's tags have no inherent order
/// (`Set`); sorting by raw UUID gives a deterministic (if not user-
/// meaningful) group order. A caller that wants tag-name order re-sorts the
/// result using its own tag lookup — this module doesn't have tag titles to
/// sort by.
private func tagGroupKeys<Candidate: ViewCandidate>(for candidate: Candidate) -> [GroupKey] {
  guard !candidate.tagIDs.isEmpty else { return [.tag(nil)] }
  return candidate.tagIDs.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }.map {
    .tag($0)
  }
}

private func singleGroupKey<Candidate: ViewCandidate>(
  for candidate: Candidate,
  grouping: Grouping,
  now: Date,
  calendar: Calendar
) -> GroupKey {
  switch grouping {
  case .none: return .none
  case .area: return .area(candidate.areaID)
  case .project: return .project(candidate.projectID)
  case .priority: return .priority(candidate.priority)
  case .energy: return .energy(candidate.energyID)
  case .due: return .due(dueBucket(candidate.dueDate, now: now, calendar: calendar))
  case .tag: return .tag(nil)  // unreachable: `.tag` is handled by `groupCandidates` directly.
  }
}

private func dueBucket(_ date: Date?, now: Date, calendar: Calendar) -> DueBucket {
  guard let date else { return .none }
  let today = calendar.startOfDay(for: now)
  let day = calendar.startOfDay(for: date)
  let offsetFromToday = calendar.dateComponents([.day], from: today, to: day).day ?? 0
  if offsetFromToday <= 0 { return .today }
  let endOfWeek = DateAnchor.endOfWeek.resolvedDay(now: now, calendar: calendar)
  let endOfWeekOffset = calendar.dateComponents([.day], from: today, to: endOfWeek).day ?? 0
  return offsetFromToday <= endOfWeekOffset ? .thisWeek : .later
}

/// Groups `candidates` by however many keys `keysFor` returns per candidate
/// (more than one for `.tag`'s multi-membership), preserving both each
/// group's internal order and the groups' own first-appearance order.
private func bucket<Candidate: ViewCandidate>(
  _ candidates: [Candidate],
  keysFor: (Candidate) -> [GroupKey]
) -> [Group<Candidate>] {
  var order: [GroupKey] = []
  var membership: [GroupKey: [Candidate]] = [:]
  for candidate in candidates {
    for key in keysFor(candidate) {
      if membership[key] == nil {
        order.append(key)
        membership[key] = []
      }
      membership[key]?.append(candidate)
    }
  }
  return order.map { Group(key: $0, candidates: membership[$0] ?? []) }
}
