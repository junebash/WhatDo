import Foundation
import SharedModels
import Testing

@testable import ViewSpec

/// DO-34: the default Today preset, "planned-for-today ∪ due-today ∪ top
/// urgency," honoring the engage-visibility predicate. These tests prove
/// the union's three branches independently admit a matching candidate and
/// that the (not-yet-built, DO-41/42) visibility predicate is load-bearing
/// — Today's own filter carries no status condition, so **only** the
/// predicate keeps a terminal/non-actionable action out of the union.
@Suite("Today preset (DO-34)") struct TodayPresetTests {
  /// A stand-in for DO-41/42's real engage-visibility predicate: admits
  /// only `.toDo` actions. This module doesn't implement the real gate (see
  /// `Evaluation.swift`'s `EngageVisibilityPredicate` doc comment) — this
  /// closure exists solely to prove the seam is load-bearing in these
  /// tests, not to stand in for the shipped rule (which will also fold in
  /// container-chain gating this stand-in doesn't attempt).
  private static let toDoOnlyVisibility: EngageVisibilityPredicate<TestCandidate> = {
    candidate,
    _ in candidate.status == .toDo
  }

  /// ``ViewSpec/defaultTodayTopUrgencyCount`` is 12, so a pool of only a
  /// handful of candidates makes "top 12" trivially everyone — not a useful
  /// test of the topUrgency *branch specifically*. These 11 filler
  /// candidates, scored between an intentionally-excluded low-scorer and
  /// the branch's own high-scoring candidate, occupy the rest of the top-12
  /// so an unrelated, low-scoring candidate is provably left out.
  private static func topUrgencyFillers(count: Int = 11) -> ([TestCandidate], [String: Double]) {
    let fillers = (1...count).map { TestCandidate(id: "filler\($0)", status: .toDo) }
    let scores = Dictionary(
      uniqueKeysWithValues: fillers.enumerated().map { index, filler in
        (filler.id, Double(1_000 - index))
      }
    )
    return (fillers, scores)
  }

  @Test(
    "Today's shape: match-any over planned≤today, due≤today, topUrgency, urgency-descending sort"
  ) func todayShape() {
    #expect(Preset.today.id == Preset.todayID)
    #expect(Preset.today.name == "Today")
    #expect(Preset.today.isSeeded)
    #expect(Preset.today.sortIndex == 0)
    #expect(Preset.today.view.filter.match == .any)
    #expect(Preset.today.view.filter.conditions.count == 3)
    #expect(Preset.today.view.sort == .urgencyDescending)
    #expect(Preset.today.view.includeInbox)
    #expect(Preset.today.view.limit == .all)
  }

  @Test("Today's ViewSpec pins its exact wire shape — presets sync, so this shape is stable API")
  func todayViewSpecWire() throws {
    let json = """
      {"displayMode":"rankedList","filter":{"conditions":[{"planned":{"_0":{"isOnOrBefore":{"_0":\
      {"today":{}}}}}},{"due":{"_0":{"isOnOrBefore":{"_0":{"today":{}}}}}},{"topUrgency":{"count"\
      :12}}],"match":"any"},"grouping":"none","includeInbox":true,"limit":{"all":{}},"sort":{"dir\
      ection":"descending","field":"urgency"}}
      """
    let decoded = try JSONDecoder.whatDo.decode(ViewSpec.self, from: Data(json.utf8))
    #expect(decoded == ViewSpec.today)
    let reencoded = try JSONEncoder.whatDo.encode(decoded)
    #expect(String(data: reencoded, encoding: .utf8) == json)
  }

  @Test("Preset.today pins the well-known seeded shape") func presetTodayWire() throws {
    let data = try JSONEncoder.whatDo.encode(Preset.today)
    let json = try #require(String(data: data, encoding: .utf8))
    #expect(json.contains(#""id":"00000000-0000-0000-0000-00000000700D""#))
    #expect(json.contains(#""isSeeded":true"#))
    #expect(json.contains(#""name":"Today""#))
    #expect(json.contains(#""sortIndex":0"#))

    let decoded = try JSONDecoder.whatDo.decode(Preset.self, from: data)
    #expect(decoded == Preset.today)
  }

  @Test(
    "the union admits a planned-today-only, a due-today-only, and a top-urgency-only action, and excludes an unrelated one"
  ) func unionAdmitsEachBranchIndependently() {
    let today = utcDate(year: 2_026, month: 6, day: 1)

    let plannedTodayOnly = TestCandidate(id: "plannedToday", status: .toDo, plannedDate: today)
    let dueTodayOnly = TestCandidate(id: "dueToday", status: .toDo, dueDate: today)
    // No planned/due date at all, but scores far above everyone else —
    // admitted purely by the topUrgency(N) branch.
    let topUrgencyOnly = TestCandidate(id: "topUrgency", status: .toDo)
    let unrelated = TestCandidate(
      id: "unrelated",
      status: .toDo,
      dueDate: utcDate(year: 2_026, month: 6, day: 10),
      plannedDate: utcDate(year: 2_026, month: 6, day: 10)
    )

    let (fillers, fillerScores) = Self.topUrgencyFillers()
    var scores: [String: Double] = fillerScores
    scores["plannedToday"] = 1
    scores["dueToday"] = 1
    scores["topUrgency"] = 1_000
    scores["unrelated"] = 1

    let result = evaluate(
      view: .today,
      candidates: [plannedTodayOnly, dueTodayOnly, topUrgencyOnly, unrelated] + fillers,
      scores: scores,
      now: today,
      visibility: Self.toDoOnlyVisibility
    )

    // Each branch's representative is admitted (fillers legitimately
    // qualify via their own high scores too, which is correct — they exist
    // only to crowd `unrelated` out of the rank branch, not to be excluded
    // themselves).
    let ids = Set(result.flattened.map(\.id))
    #expect(ids.isSuperset(of: ["plannedToday", "dueToday", "topUrgency"]))
    #expect(!ids.contains("unrelated"))
  }

  @Test("the visibility predicate is load-bearing: a Done action planned today is still excluded")
  func visibilityPredicateExcludesTerminalAction() {
    let today = utcDate(year: 2_026, month: 6, day: 1)
    let done = TestCandidate(id: "done", status: .done, plannedDate: today)

    let result = evaluate(
      view: .today,
      candidates: [done],
      scores: [:],
      now: today,
      visibility: Self.toDoOnlyVisibility
    )

    #expect(result.flattened.isEmpty)
  }

  @Test(
    "with no visibility predicate wired (the seam's all-admit default), the same Done action leaks through"
  ) func defaultPermissiveVisibilityAdmitsEverything() {
    // This is the failure mode the seam exists to prevent once DO-41/42
    // lands: proving the default is permissive (not "everyone is excluded
    // by default") shows why a real caller *must* supply a real predicate
    // for engage, and why it's correct for a Planning View (which wants to
    // see everything) to rely on that same default.
    let today = utcDate(year: 2_026, month: 6, day: 1)
    let done = TestCandidate(id: "done", status: .done, plannedDate: today)

    let result = evaluate(view: .today, candidates: [done], scores: [:], now: today)

    #expect(result.flattened.map(\.id) == ["done"])
  }

  @Test("includeInbox re-admits a Triage action that also matches a union branch")
  func includeInboxReadmitsTriageIntoTheUnion() {
    let today = utcDate(year: 2_026, month: 6, day: 1)
    let triagePlannedToday = TestCandidate(id: "triage", status: .triage, plannedDate: today)

    let result = evaluate(
      view: .today,
      candidates: [triagePlannedToday],
      scores: [:],
      now: today,
      visibility: Self.toDoOnlyVisibility
    )

    // Today's `includeInbox` defaults `true`, so the Triage item is
    // re-admitted to the base pool and then matches the planned-today
    // branch of the union.
    #expect(result.flattened.map(\.id) == ["triage"])
  }

  @Test(
    "Today's date conditions never rot: the same candidate matches on its planned day across clock ticks"
  ) func todayTracksTheClock() {
    let plannedDay = utcDate(year: 2_026, month: 6, day: 1)
    let candidate = TestCandidate(id: "a", status: .toDo, plannedDate: plannedDay)
    // 12 higher-scoring fillers so `a` (unscored, defaults to 0) never
    // qualifies via the topUrgency branch — isolating this test to the
    // planned-date branch's own clock sensitivity.
    let (fillers, fillerScores) = Self.topUrgencyFillers(count: 12)
    let candidates = [candidate] + fillers

    let onDay = evaluate(
      view: .today,
      candidates: candidates,
      scores: fillerScores,
      now: plannedDay,
      visibility: Self.toDoOnlyVisibility
    )
    #expect(onDay.flattened.map(\.id).contains("a"))

    let dayAfter = evaluate(
      view: .today,
      candidates: candidates,
      scores: fillerScores,
      now: utcDate(year: 2_026, month: 6, day: 2),
      visibility: Self.toDoOnlyVisibility
    )
    // "on or before today" (DO-99 O-6's inclusive reading) keeps admitting
    // it the day after, too — an overdue plan doesn't vanish from Today.
    #expect(dayAfter.flattened.map(\.id).contains("a"))

    let dayBefore = evaluate(
      view: .today,
      candidates: candidates,
      scores: fillerScores,
      now: utcDate(year: 2_026, month: 5, day: 31),
      visibility: Self.toDoOnlyVisibility
    )
    // `a`'s own score (unscored, defaults to 0) never qualifies via the
    // topUrgency branch — the fillers occupy all 12 rank slots — so its
    // absence here is purely the planned-date branch going silent before
    // the planned day, proving the clock (not the rank branch) drives it.
    #expect(!dayBefore.flattened.map(\.id).contains("a"))
  }
}
