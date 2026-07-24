import Foundation
import SharedModels
import Testing

@testable import ViewSpec

/// Unit-level coverage for the condition-value matching primitives
/// (``SetMatch``, ``RangeMatch``, ``DateMatch``) directly, rather than only
/// through a full ``evaluate(view:candidates:scores:now:visibility:)`` call
/// — DO-38's "Done when" calls for exhaustive testability, and these are the
/// pure functions every ``Condition`` case ultimately delegates to.
/// ``EvaluationTests`` and ``TodayPresetTests`` cover the `.anyOf`/
/// `.isOnOrBefore`/`topUrgency` paths end-to-end already; this suite fills in
/// the operator branches those higher-level tests don't happen to exercise.
@Suite("Condition-value matching") struct MatchingTests {
  // MARK: - SetMatch, single-value overload (priority, status, energy, area)

  @Test("SetMatch.anyOf on a single optional value: nil never matches, a listed value does")
  func setMatchAnyOfOptional() {
    let match = SetMatch(op: .anyOf, values: [Priority.high])
    #expect(match.matches(Priority?.some(.high)))
    #expect(!match.matches(Priority?.some(.low)))
    #expect(!match.matches(Priority?.none))
  }

  @Test("SetMatch.noneOf on a single optional value: nil trivially matches, a listed value doesn't")
  func setMatchNoneOfOptional() {
    let match = SetMatch(op: .noneOf, values: [Priority.high])
    #expect(!match.matches(Priority?.some(.high)))
    #expect(match.matches(Priority?.some(.low)))
    #expect(match.matches(Priority?.none))
  }

  // MARK: - SetMatch, Set overload (tags)

  @Test("SetMatch.anyOf on a Set: any overlap matches, no overlap (including empty) doesn't")
  func setMatchAnyOfSet() {
    let match = SetMatch(op: .anyOf, values: [1, 2])
    #expect(match.matches(Set([2, 3])))
    #expect(!match.matches(Set([3, 4])))
    #expect(!match.matches(Set<Int>()))
  }

  @Test(
    "SetMatch.noneOf on a Set: no overlap matches, including the empty-set case; any overlap doesn't"
  ) func setMatchNoneOfSet() {
    let match = SetMatch(op: .noneOf, values: [1, 2])
    #expect(match.matches(Set([3, 4])))
    #expect(match.matches(Set<Int>()))
    #expect(!match.matches(Set([2, 3])))
  }

  // MARK: - RangeMatch (time available)

  @Test("RangeMatch never matches a nil value") func rangeMatchNilNeverMatches() {
    #expect(!RangeMatch.lessThanOrEqual(1_800).matches(Int?.none))
  }

  @Test("RangeMatch.lessThanOrEqual is inclusive at the bound") func rangeMatchLessThanOrEqual() {
    let match = RangeMatch.lessThanOrEqual(1_800)
    #expect(match.matches(1_800))
    #expect(match.matches(900))
    #expect(!match.matches(1_801))
  }

  @Test("RangeMatch.greaterThanOrEqual is inclusive at the bound")
  func rangeMatchGreaterThanOrEqual() {
    let match = RangeMatch.greaterThanOrEqual(600)
    #expect(match.matches(600))
    #expect(match.matches(1_200))
    #expect(!match.matches(599))
  }

  @Test("RangeMatch.between is inclusive at both bounds") func rangeMatchBetween() {
    let match = RangeMatch.between(600, 1_800)
    #expect(match.matches(600))
    #expect(match.matches(1_800))
    #expect(match.matches(1_200))
    #expect(!match.matches(599))
    #expect(!match.matches(1_801))
  }

  // MARK: - DateMatch (due / defer / planned)

  private static let calendar = viewSpecUTCCalendar
  private static let today = utcDate(year: 2_026, month: 3, day: 10)

  @Test("DateMatch.isSet / .isNotSet") func dateMatchSetness() {
    #expect(DateMatch.isSet.matches(Self.today, now: Self.today, calendar: Self.calendar))
    #expect(!DateMatch.isSet.matches(nil, now: Self.today, calendar: Self.calendar))
    #expect(DateMatch.isNotSet.matches(nil, now: Self.today, calendar: Self.calendar))
    #expect(!DateMatch.isNotSet.matches(Self.today, now: Self.today, calendar: Self.calendar))
  }

  @Test("DateMatch.isBefore/.isAfter are strict, day-granular, and exclude the anchor day itself")
  func dateMatchStrictBeforeAfter() {
    let dayBefore = utcDate(year: 2_026, month: 3, day: 9)
    let dayAfter = utcDate(year: 2_026, month: 3, day: 11)

    #expect(DateMatch.isBefore(.today).matches(dayBefore, now: Self.today, calendar: Self.calendar))
    #expect(
      !DateMatch.isBefore(.today).matches(Self.today, now: Self.today, calendar: Self.calendar)
    )
    #expect(!DateMatch.isBefore(.today).matches(dayAfter, now: Self.today, calendar: Self.calendar))

    #expect(DateMatch.isAfter(.today).matches(dayAfter, now: Self.today, calendar: Self.calendar))
    #expect(
      !DateMatch.isAfter(.today).matches(Self.today, now: Self.today, calendar: Self.calendar)
    )
    #expect(!DateMatch.isAfter(.today).matches(dayBefore, now: Self.today, calendar: Self.calendar))
  }

  @Test("DateMatch.isWithinDays is a forward-looking window; overdue doesn't satisfy it")
  func dateMatchIsWithinDays() {
    let match = DateMatch.isWithinDays(3)
    #expect(match.matches(Self.today, now: Self.today, calendar: Self.calendar))
    #expect(
      match.matches(
        utcDate(year: 2_026, month: 3, day: 13),
        now: Self.today,
        calendar: Self.calendar
      )
    )
    #expect(
      !match.matches(
        utcDate(year: 2_026, month: 3, day: 14),
        now: Self.today,
        calendar: Self.calendar
      )
    )
    #expect(
      !match.matches(
        utcDate(year: 2_026, month: 3, day: 9),
        now: Self.today,
        calendar: Self.calendar
      ),
      "an already-overdue date is not 'within' a forward-looking window"
    )
  }

  @Test("DateAnchor.endOfWeek resolves to the upcoming (or current) Sunday")
  func dateAnchorEndOfWeek() {
    // 2026-03-10 is a Tuesday; the following Sunday is 2026-03-15.
    let sunday = DateAnchor.endOfWeek.resolvedDay(now: Self.today, calendar: Self.calendar)
    #expect(Self.calendar.component(.weekday, from: sunday) == 1)
    #expect(sunday >= Self.calendar.startOfDay(for: Self.today))

    // On a Sunday itself, end-of-week resolves to that same day.
    let onSunday = utcDate(year: 2_026, month: 3, day: 15)
    let resolvedOnSunday = DateAnchor.endOfWeek.resolvedDay(now: onSunday, calendar: Self.calendar)
    #expect(resolvedOnSunday == Self.calendar.startOfDay(for: onSunday))
  }

  // MARK: - Availability, via a full evaluate() call (Availability has no standalone matcher)

  @Test("the availability condition matches by exact equality") func availabilityCondition() {
    let available = TestCandidate(id: "available", availability: .available)
    let blocked = TestCandidate(id: "blocked", availability: .blocked)
    let deferred = TestCandidate(id: "deferred", availability: .deferred)

    let result = evaluate(
      view: ViewSpec(filter: ViewFilter(match: .any, conditions: [.availability(.blocked)])),
      candidates: [available, blocked, deferred],
      scores: [:],
      now: .now
    )

    #expect(result.flattened.map(\.id) == ["blocked"])
  }
}
