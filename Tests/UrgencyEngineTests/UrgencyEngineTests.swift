import Dependencies
import DependenciesTestSupport
import Foundation
import SharedModels
import SharedUtilities
import Testing

@testable import UrgencyEngine

@Suite("UrgencyEngine", .dependency(\.uuid, .incrementing)) struct UrgencyEngineTests {
  static let now = Date(timeIntervalSince1970: 1_000_000)

  @Test("priority term scores by configured coefficient, no age offset")
  func priorityTermCoefficient() {
    let term = PriorityTerm()
    let none = Action(title: "none", priority: .none, createdAt: Self.now)
    let high = Action(title: "high", priority: .high, createdAt: Self.now)

    #expect(term.term(for: none, now: Self.now).contribution == 0)
    #expect(
      term.term(for: high, now: Self.now).contribution == PriorityTerm.defaultCoefficients[.high])
  }

  @Test("age term accrues from the available date, not creation, when deferred")
  func ageAccruesFromAvailableDate() {
    let term = AgeTerm(coefficientPerDay: 1)
    let createdAt = Self.now.addingTimeInterval(-10 * 86400)
    let deferDate = Self.now.addingTimeInterval(-3 * 86400)
    let action = Action(
      title: "deferred", priority: .none, deferDate: deferDate, createdAt: createdAt)

    let magnitude = term.term(for: action, now: Self.now).magnitude
    #expect(abs(magnitude - 3) < 0.0001)
  }

  @Test("age term is zero while a deferred action's available date is still future")
  func ageIsZeroBeforeAvailable() {
    let term = AgeTerm(coefficientPerDay: 1)
    let futureDeferDate = Self.now.addingTimeInterval(5 * 86400)
    let action = Action(title: "not yet available", deferDate: futureDeferDate, createdAt: Self.now)

    #expect(term.term(for: action, now: Self.now).magnitude == 0)
  }

  @Test("age term falls back to createdAt when no defer date is set") func ageFallsBackToCreatedAt()
  {
    let term = AgeTerm(coefficientPerDay: 1)
    let createdAt = Self.now.addingTimeInterval(-2 * 86400)
    let action = Action(title: "no defer", createdAt: createdAt)

    let magnitude = term.term(for: action, now: Self.now).magnitude
    #expect(abs(magnitude - 2) < 0.0001)
  }

  @Test("urgency sums every term's weighted contribution") func urgencySumsContributions() {
    let scorer = UrgencyScorer.standard(
      priority: PriorityTerm(coefficients: [.none: 0, .high: 10]),
      age: AgeTerm(coefficientPerDay: 2))
    let createdAt = Self.now.addingTimeInterval(-5 * 86400)
    let action = Action(title: "urgent", priority: .high, createdAt: createdAt)

    let score = urgency(for: action, now: Self.now, scorer: scorer)
    #expect(abs(score - (10 + 2 * 5)) < 0.0001)
  }

  @Test("urgency is a pure function: same inputs, same output, no caching side effects")
  func urgencyIsPure() {
    let action = Action(
      title: "pure", priority: .medium, createdAt: Self.now.addingTimeInterval(-86400))
    let first = urgency(for: action, now: Self.now)
    let second = urgency(for: action, now: Self.now)
    #expect(first == second)
  }

  @Test("higher-priority, older actions outrank lower-priority, newer ones")
  func sortedByUrgencyOrdersDescending() {
    let low = Action(
      title: "low priority, ancient", priority: .low,
      createdAt: Self.now.addingTimeInterval(-30 * 86400))
    let high = Action(title: "high priority, fresh", priority: .high, createdAt: Self.now)
    let none = Action(title: "no priority, fresh", priority: .none, createdAt: Self.now)

    let sorted = [none, low, high].sortedByUrgency(now: Self.now)

    #expect(
      sorted.map(\.title) == [
        "high priority, fresh", "low priority, ancient", "no priority, fresh",
      ])
  }

  @Test("changing the user-set priority coefficient reorders the sorted list")
  func changingCoefficientReordersList() {
    let veryOldLowPriority = Action(
      title: "old, low priority", priority: .low,
      createdAt: Self.now.addingTimeInterval(-100 * 86400))
    let freshHighPriority = Action(
      title: "fresh, high priority", priority: .high, createdAt: Self.now)

    // With a small age weight and the default priority coefficients, priority
    // dominates: the fresh high-priority action outranks the ancient low one.
    let defaultScorer = UrgencyScorer.standard(age: AgeTerm(coefficientPerDay: 0.01))
    let defaultOrder = [veryOldLowPriority, freshHighPriority].sortedByUrgency(
      now: Self.now, scorer: defaultScorer)
    #expect(defaultOrder.map(\.title) == ["fresh, high priority", "old, low priority"])

    // Zeroing out the priority coefficient (a user tuning it down) flips the
    // order: with no priority weight, age alone decides, and the ancient
    // action wins.
    let noPriorityWeightScorer = UrgencyScorer.standard(
      priority: PriorityTerm(coefficients: [.none: 0, .low: 0, .medium: 0, .high: 0]),
      age: AgeTerm(coefficientPerDay: 0.01))
    let reordered = [veryOldLowPriority, freshHighPriority].sortedByUrgency(
      now: Self.now, scorer: noPriorityWeightScorer)
    #expect(reordered.map(\.title) == ["old, low priority", "fresh, high priority"])
  }

  @Test("sort recomputes as the clock ticks, not from any stored order")
  func sortRecomputesOnTimeTick() {
    let recent = Action(
      title: "recent", priority: .low, createdAt: Self.now.addingTimeInterval(-1 * 86400))
    let older = Action(
      title: "older", priority: .low, createdAt: Self.now.addingTimeInterval(-2 * 86400))

    let atCreation = [recent, older].sortedByUrgency(now: Self.now)
    #expect(atCreation.map(\.title) == ["older", "recent"])

    let muchLater = Self.now.addingTimeInterval(365 * 86400)
    let laterSort = [recent, older].sortedByUrgency(now: muchLater)
    #expect(laterSort.map(\.title) == ["older", "recent"])
  }

  // MARK: DO-49 — due-date proximity term

  @Test("due term is silent well before the horizon") func dueTermSilentBeforeHorizon() {
    let term = DueDateTerm(coefficient: 1, horizonDays: 14)
    let dueDate = Self.now.addingTimeInterval(30 * 86400)
    let action = Action(title: "far out", dueDate: dueDate, createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(result.magnitude == 0)
    #expect(result.detail == "due in 30 days")
  }

  @Test("due term rises approaching the due date, within the horizon")
  func dueTermRisesApproachingDueDate() {
    let term = DueDateTerm(coefficient: 1, horizonDays: 14)
    let closeDueDate = Self.now.addingTimeInterval(3 * 86400)
    let fartherDueDate = Self.now.addingTimeInterval(10 * 86400)
    let close = Action(title: "close", dueDate: closeDueDate, createdAt: Self.now)
    let farther = Action(title: "farther", dueDate: fartherDueDate, createdAt: Self.now)

    let closeMagnitude = term.term(for: close, now: Self.now).magnitude
    let fartherMagnitude = term.term(for: farther, now: Self.now).magnitude
    #expect(closeMagnitude > fartherMagnitude)
    #expect(abs(closeMagnitude - 11) < 0.0001)  // horizon(14) - daysUntilDue(3)
    #expect(term.term(for: close, now: Self.now).detail == "due in 3 days")
  }

  @Test("due term peaks at the horizon magnitude exactly on the due date") func dueTermOnDueDate() {
    let term = DueDateTerm(coefficient: 2, horizonDays: 14)
    let action = Action(title: "due today", dueDate: Self.now, createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(abs(result.magnitude - 14) < 0.0001)
    #expect(result.detail == "due today")
    #expect(abs(result.contribution - 28) < 0.0001)
  }

  @Test("due term keeps rising, uncapped, the longer an action sits overdue")
  func dueTermRisesPastDue() {
    let term = DueDateTerm(coefficient: 1, horizonDays: 14)
    let dueDate = Self.now.addingTimeInterval(-5 * 86400)
    let action = Action(title: "overdue", dueDate: dueDate, createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(abs(result.magnitude - 19) < 0.0001)  // horizon(14) + overdueDays(5)
    #expect(result.detail == "overdue by 5 days")
  }

  @Test("due term contributes nothing when the action has no due date") func dueTermNoDueDate() {
    let term = DueDateTerm()
    let action = Action(title: "undated", createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(result.magnitude == 0)
    #expect(result.detail == "no due date")
  }

  @Test("a near due date outranks an otherwise-identical action with none")
  func nearDueDateOutranksUndated() {
    let scorer = UrgencyScorer.standard()
    let dueSoon = Action(
      title: "due soon", dueDate: Self.now.addingTimeInterval(2 * 86400), createdAt: Self.now)
    let undated = Action(title: "undated", createdAt: Self.now)

    let sorted = [undated, dueSoon].sortedByUrgency(now: Self.now, scorer: scorer)
    #expect(sorted.map(\.title) == ["due soon", "undated"])
  }

  @Test("equal scores break ties deterministically by id") func tiesBreakById() {
    let a = Action(
      id: EntityID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()),
      title: "a", createdAt: Self.now)
    let b = Action(
      id: EntityID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()),
      title: "b", createdAt: Self.now)

    let sorted = [b, a].sortedByUrgency(now: Self.now)
    #expect(sorted.map(\.id) == [a.id, b.id])
  }
}
