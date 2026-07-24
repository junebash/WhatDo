import Foundation
import SharedModels
import SharedUtilities
import Tagged
import Testing

@testable import ViewSpec

/// Exercises ``evaluate(view:candidates:scores:now:visibility:)`` — DO-38's
/// "Done when" pure-evaluation contract — against the ``TestCandidate``
/// fixture. Organized around the forced requirements DO-99's design doc
/// (docs/design/preset-editor.md) added to DO-38's original five-tuple: the
/// match-any/match-all combinator, the two-pass rank-relative evaluation,
/// relative date anchors, and the `unknown` forward-compat carrier's
/// evaluation-time behavior.
@Suite("ViewSpec evaluation") struct EvaluationTests {

  // MARK: - Match-any / match-all (DO-99 §4.2 call-out 2b)

  @Test("match-all with zero conditions admits everything") func matchAllEmptyAdmitsAll() {
    let candidates = [TestCandidate(id: "a"), TestCandidate(id: "b")]
    let result = evaluate(
      view: ViewSpec(filter: ViewFilter(match: .all, conditions: [])),
      candidates: candidates,
      scores: [:],
      now: .now
    )
    #expect(result.flattened.map(\.id) == ["a", "b"])
  }

  @Test("match-any with zero conditions admits nothing — the empty-filter asymmetry")
  func matchAnyEmptyAdmitsNothing() {
    let candidates = [TestCandidate(id: "a"), TestCandidate(id: "b")]
    let result = evaluate(
      view: ViewSpec(filter: ViewFilter(match: .any, conditions: [])),
      candidates: candidates,
      scores: [:],
      now: .now
    )
    #expect(result.flattened.isEmpty)
  }

  @Test("match-any is a true union: any single satisfied condition admits the candidate")
  func matchAnyUnion() {
    let candidates = [
      TestCandidate(id: "highPriority", priority: .high),
      TestCandidate(id: "lowPriority", priority: .low),
      TestCandidate(id: "neitherPriority", priority: .none),
    ]
    let filter = ViewFilter(
      match: .any,
      conditions: [
        .priority(SetMatch(op: .anyOf, values: [.high])),
        .priority(SetMatch(op: .anyOf, values: [.low])),
      ]
    )
    let result = evaluate(
      view: ViewSpec(filter: filter),
      candidates: candidates,
      scores: [:],
      now: .now
    )
    #expect(Set(result.flattened.map(\.id)) == ["highPriority", "lowPriority"])
  }

  @Test("match-all requires every condition: a candidate satisfying only one is excluded")
  func matchAllIntersection() {
    let candidates = [
      TestCandidate(id: "both", priority: .high, tagIDs: []),
      TestCandidate(id: "priorityOnly", priority: .high, timeAvailable: 10_000),
    ]
    let filter = ViewFilter(
      match: .all,
      conditions: [
        .priority(SetMatch(op: .anyOf, values: [.high])), .timeAvailable(.lessThanOrEqual(1_800)),
      ]
    )
    // Neither candidate has `timeAvailable <= 1800`: "both" has none set
    // (excluded per RangeMatch's documented "unset never matches" rule) and
    // "priorityOnly" is set but over the bound — proves AND requires every
    // condition, not just the named one.
    let result = evaluate(
      view: ViewSpec(filter: filter),
      candidates: candidates,
      scores: [:],
      now: .now
    )
    #expect(result.flattened.isEmpty)
  }

  // MARK: - Two-pass rank-relative evaluation (DO-99 §4.2 call-out 1)

  @Test("topUrgency ranks over the base pool, not the post-other-conditions survivors")
  func topUrgencyRanksOverBasePool() {
    // Four candidates, all visible. Only x/y/z are status == .toDo. `w` is
    // not, but scores far higher than everyone else. Filter:
    // ALL(status == .toDo, topUrgency(1)).
    //
    // If rank were (incorrectly) computed only among candidates that already
    // pass `status == .toDo`, `x` (highest of {x,y,z}) would be rank-1 and
    // the filter would report `[x]`. The correct two-pass evaluation ranks
    // over the *entire* base pool first: `w` is the global rank-1, `w`
    // fails the status condition, so **no** candidate satisfies both — the
    // filtered result must be empty, not `[x]`.
    let x = TestCandidate(id: "x", status: .toDo)
    let y = TestCandidate(id: "y", status: .toDo)
    let z = TestCandidate(id: "z", status: .toDo)
    let w = TestCandidate(id: "w", status: .backlog)
    let scores: [String: Double] = ["x": 100, "y": 50, "z": 10, "w": 1_000]

    let filter = ViewFilter(
      match: .all,
      conditions: [.status(SetMatch(op: .anyOf, values: [.toDo])), .topUrgency(count: 1)]
    )
    let result = evaluate(
      view: ViewSpec(filter: filter),
      candidates: [x, y, z, w],
      scores: scores,
      now: .now,
      visibility: { _, _ in true }
    )
    #expect(result.flattened.isEmpty)
  }

  @Test("topUrgency(N) selects exactly the top N scores, ties broken by input order")
  func topUrgencySelectsExactlyN() {
    let candidates = (1...5).map { TestCandidate(id: "c\($0)") }
    let scores: [String: Double] = ["c1": 5, "c2": 4, "c3": 3, "c4": 2, "c5": 1]
    let filter = ViewFilter(match: .any, conditions: [.topUrgency(count: 2)])
    let result = evaluate(
      view: ViewSpec(filter: filter),
      candidates: candidates,
      scores: scores,
      now: .now
    )
    #expect(Set(result.flattened.map(\.id)) == ["c1", "c2"])
  }

  // MARK: - Relative date anchors (DO-99 §4.2 call-out 3 — anti-midnight-rot)

  @Test("is-on-or-before-today tracks the clock, not a baked-in date")
  func relativeAnchorTracksClock() {
    let plannedDay = utcDate(year: 2_026, month: 3, day: 10)
    let candidate = TestCandidate(id: "a", plannedDate: plannedDay)
    let filter = ViewFilter(match: .any, conditions: [.planned(.isOnOrBefore(.today))])
    let view = ViewSpec(filter: filter)

    let dayBefore = utcDate(year: 2_026, month: 3, day: 9)
    #expect(
      evaluate(view: view, candidates: [candidate], scores: [:], now: dayBefore).flattened.isEmpty
    )

    let onDay = utcDate(year: 2_026, month: 3, day: 10)
    #expect(
      evaluate(view: view, candidates: [candidate], scores: [:], now: onDay).flattened.map(\.id)
        == ["a"]
    )

    let dayAfter = utcDate(year: 2_026, month: 3, day: 11)
    #expect(
      evaluate(view: view, candidates: [candidate], scores: [:], now: dayAfter).flattened.map(\.id)
        == ["a"]
    )
  }

  // MARK: - includeInbox × visibility predicate seam

  @Test("the visibility predicate excludes a non-triage candidate regardless of includeInbox")
  func visibilityExcludesNonTriage() {
    let candidate = TestCandidate(id: "a", status: .backlog)
    let view = ViewSpec(filter: ViewFilter(match: .all, conditions: []), includeInbox: true)
    let result = evaluate(
      view: view,
      candidates: [candidate],
      scores: [:],
      now: .now,
      visibility: { _, _ in false }
    )
    #expect(result.flattened.isEmpty)
  }

  @Test("includeInbox=true re-admits a Triage candidate the visibility gate excludes")
  func includeInboxReadmitsTriage() {
    let candidate = TestCandidate(id: "a", status: .triage)
    let view = ViewSpec(filter: ViewFilter(match: .all, conditions: []), includeInbox: true)
    // A stand-in for DO-41's real gate: it excludes Triage outright.
    let result = evaluate(
      view: view,
      candidates: [candidate],
      scores: [:],
      now: .now,
      visibility: { candidate, _ in candidate.status == .toDo }
    )
    #expect(result.flattened.map(\.id) == ["a"])
  }

  @Test("includeInbox=false leaves a Triage candidate excluded even though it'd otherwise match")
  func includeInboxFalseExcludesTriage() {
    let candidate = TestCandidate(id: "a", status: .triage)
    let view = ViewSpec(filter: ViewFilter(match: .all, conditions: []), includeInbox: false)
    let result = evaluate(
      view: view,
      candidates: [candidate],
      scores: [:],
      now: .now,
      visibility: { candidate, _ in candidate.status == .toDo }
    )
    #expect(result.flattened.isEmpty)
  }

  // MARK: - The `unknown` carrier is skipped in evaluation, never a veto

  @Test(
    "an unknown condition alone is skipped, not failed: match-all with only an unknown condition admits everything"
  ) func matchAllAllUnknownAdmitsEverything() {
    let candidate = TestCandidate(id: "a")
    let raw = Condition.unknown(RawCondition(field: "somethingNewer", payload: .bool(true)))

    // Every condition present is unknown, so there is nothing left to
    // `allSatisfy` after partitioning — the documented empty-filter fallback
    // ("admits everything") applies, not "admits nothing." Before the fix,
    // `.unknown`'s own always-`false` verdict fed straight into `allSatisfy`
    // and forced this to empty.
    let matchAll = evaluate(
      view: ViewSpec(filter: ViewFilter(match: .all, conditions: [raw])),
      candidates: [candidate],
      scores: [:],
      now: .now
    )
    #expect(matchAll.flattened.map(\.id) == ["a"])
  }

  @Test(
    "a mixed known+unknown match-all filter is skipped, not vetoed: a candidate satisfying the known condition still matches, one that doesn't is still excluded"
  ) func matchAllMixedKnownAndUnknownSkipsUnknown() {
    let matching = TestCandidate(id: "matches", status: .toDo)
    let nonMatching = TestCandidate(id: "doesNotMatch", status: .triage)
    let raw = Condition.unknown(RawCondition(field: "somethingNewer", payload: .bool(true)))
    let filter = ViewFilter(
      match: .all,
      conditions: [.status(SetMatch(op: .anyOf, values: [.toDo])), raw]
    )

    // Before the fix, the unknown condition's always-`false` verdict vetoed
    // `allSatisfy` for every candidate, including `matching` — a synced
    // preset with one AND-ed condition this build doesn't recognize would
    // silently render empty even for rows that satisfy every condition it
    // does understand.
    let result = evaluate(
      view: ViewSpec(filter: filter),
      candidates: [matching, nonMatching],
      scores: [:],
      now: .now
    )
    #expect(result.flattened.map(\.id) == ["matches"])
  }

  @Test("an unknown condition never matches on its own, but doesn't poison a match-any union")
  func matchAnyUnknownStaysInert() {
    let candidate = TestCandidate(id: "a")
    let raw = Condition.unknown(RawCondition(field: "somethingNewer", payload: .bool(true)))

    let matchAny = evaluate(
      view: ViewSpec(
        filter: ViewFilter(
          match: .any,
          conditions: [raw, .priority(SetMatch(op: .anyOf, values: [.none]))]
        )
      ),
      candidates: [candidate],
      scores: [:],
      now: .now
    )
    // The known sibling condition still admits the candidate — `unknown`
    // being inert doesn't poison the rest of a match-any union.
    #expect(matchAny.flattened.map(\.id) == ["a"])
  }

  // MARK: - Sort, limit, grouping

  @Test("descending urgency sort orders by score, ties keeping input order")
  func sortDescendingByUrgency() {
    let candidates = [TestCandidate(id: "a"), TestCandidate(id: "b"), TestCandidate(id: "c")]
    let scores: [String: Double] = ["a": 1, "b": 3, "c": 1]
    let result = evaluate(
      view: ViewSpec(sort: .urgencyDescending),
      candidates: candidates,
      scores: scores,
      now: .now
    )
    // b (3) first; a and c tie at 1 and keep their original relative order.
    #expect(result.flattened.map(\.id) == ["b", "a", "c"])
  }

  @Test("ResultLimit.top(N) caps the rendered result after sort") func limitCapsAfterSort() {
    let candidates = (1...4).map { TestCandidate(id: "c\($0)") }
    let scores: [String: Double] = ["c1": 1, "c2": 4, "c3": 3, "c4": 2]
    let result = evaluate(
      view: ViewSpec(sort: .urgencyDescending, limit: .top(2)),
      candidates: candidates,
      scores: scores,
      now: .now
    )
    #expect(result.flattened.map(\.id) == ["c2", "c3"])
    // `matchedCount` still reports every filter-matched candidate, pre-limit
    // — the numerator a "Showing N of M" footer needs before the cap.
    #expect(result.matchedCount == 4)
  }

  @Test("grouping by due date buckets today/this-week/later/none") func groupByDue() {
    let today = utcDate(year: 2_026, month: 3, day: 10)
    let candidates = [
      TestCandidate(id: "overdue", dueDate: utcDate(year: 2_026, month: 3, day: 8)),
      TestCandidate(id: "today", dueDate: utcDate(year: 2_026, month: 3, day: 10)),
      TestCandidate(id: "thisWeek", dueDate: utcDate(year: 2_026, month: 3, day: 12)),
      TestCandidate(id: "later", dueDate: utcDate(year: 2_026, month: 4, day: 1)),
      TestCandidate(id: "none", dueDate: nil),
    ]
    let result = evaluate(
      view: ViewSpec(grouping: .due),
      candidates: candidates,
      scores: [:],
      now: today
    )
    let keys = result.groups.map(\.key)
    #expect(keys.contains(.due(.today)))
    #expect(keys.contains(.due(.thisWeek)))
    #expect(keys.contains(.due(.later)))
    #expect(keys.contains(.due(.none)))
    let todayGroup = result.groups.first { $0.key == .due(.today) }
    #expect(todayGroup?.candidates.map(\.id).sorted() == ["overdue", "today"])
  }

  @Test("grouping by tag puts a multi-tagged candidate into every one of its tag groups")
  func groupByTagMultiMembership() {
    let tagA = EntityID<SharedModels.Tag>(
      rawValue: UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") ?? UUID()
    )
    let tagB = EntityID<SharedModels.Tag>(
      rawValue: UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb") ?? UUID()
    )
    let candidates = [
      TestCandidate(id: "both", tagIDs: [tagA, tagB]), TestCandidate(id: "untagged", tagIDs: []),
    ]
    let result = evaluate(
      view: ViewSpec(grouping: .tag),
      candidates: candidates,
      scores: [:],
      now: .now
    )
    let tagGroups = result.groups.filter { $0.key != .tag(nil) }
    #expect(tagGroups.count == 2)
    #expect(tagGroups.allSatisfy { $0.candidates.map(\.id) == ["both"] })
    let untaggedGroup = result.groups.first { $0.key == .tag(nil) }
    #expect(untaggedGroup?.candidates.map(\.id) == ["untagged"])
  }
}
