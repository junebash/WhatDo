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
      term.term(for: high, now: Self.now).contribution == PriorityTerm.defaultCoefficients[.high]
    )
  }

  @Test("age term accrues from the available date, not creation, when deferred")
  func ageAccruesFromAvailableDate() {
    let term = AgeTerm(coefficientPerDay: 1)
    let createdAt = Self.now.addingTimeInterval(-10 * 86400)
    let deferDate = Self.now.addingTimeInterval(-3 * 86400)
    let action = Action(
      title: "deferred",
      priority: .none,
      deferDate: deferDate,
      createdAt: createdAt
    )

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
    // Isolate to priority + age: an explicit non-triage status keeps the
    // (later-added, DO-44) default-on triage modifier out of this sum, and a
    // zero triage coefficient belt-and-suspenders the isolation regardless.
    let scorer = UrgencyScorer.standard(
      priority: PriorityTerm(coefficients: [.none: 0, .high: 10]),
      age: AgeTerm(coefficientPerDay: 2),
      triage: TriageModifierTerm(coefficient: 0)
    )
    let createdAt = Self.now.addingTimeInterval(-5 * 86400)
    let action = Action(
      title: "urgent",
      status: .toDo,
      priority: .high,
      parent: .area(EntityID<Area>(rawValue: UUID())),
      createdAt: createdAt
    )

    let score = urgency(for: action, now: Self.now, scorer: scorer)
    #expect(abs(score - (10 + 2 * 5)) < 0.0001)
  }

  @Test("urgency is a pure function: same inputs, same output, no caching side effects")
  func urgencyIsPure() {
    let action = Action(
      title: "pure",
      priority: .medium,
      createdAt: Self.now.addingTimeInterval(-86400)
    )
    let first = urgency(for: action, now: Self.now)
    let second = urgency(for: action, now: Self.now)
    #expect(first == second)
  }

  @Test("higher-priority, older actions outrank lower-priority, newer ones")
  func sortedByUrgencyOrdersDescending() {
    let low = Action(
      title: "low priority, ancient",
      priority: .low,
      createdAt: Self.now.addingTimeInterval(-30 * 86400)
    )
    let high = Action(title: "high priority, fresh", priority: .high, createdAt: Self.now)
    let none = Action(title: "no priority, fresh", priority: .none, createdAt: Self.now)

    let sorted = [none, low, high].sortedByUrgency(now: Self.now)

    #expect(
      sorted.map(\.title) == [
        "high priority, fresh", "low priority, ancient", "no priority, fresh",
      ]
    )
  }

  @Test("changing the user-set priority coefficient reorders the sorted list")
  func changingCoefficientReordersList() {
    let veryOldLowPriority = Action(
      title: "old, low priority",
      priority: .low,
      createdAt: Self.now.addingTimeInterval(-100 * 86400)
    )
    let freshHighPriority = Action(
      title: "fresh, high priority",
      priority: .high,
      createdAt: Self.now
    )

    // With a small age weight and the default priority coefficients, priority
    // dominates: the fresh high-priority action outranks the ancient low one.
    let defaultScorer = UrgencyScorer.standard(age: AgeTerm(coefficientPerDay: 0.01))
    let defaultOrder = [veryOldLowPriority, freshHighPriority].sortedByUrgency(
      now: Self.now,
      scorer: defaultScorer
    )
    #expect(defaultOrder.map(\.title) == ["fresh, high priority", "old, low priority"])

    // Zeroing out the priority coefficient (a user tuning it down) flips the
    // order: with no priority weight, age alone decides, and the ancient
    // action wins.
    let noPriorityWeightScorer = UrgencyScorer.standard(
      priority: PriorityTerm(coefficients: [.none: 0, .low: 0, .medium: 0, .high: 0]),
      age: AgeTerm(coefficientPerDay: 0.01)
    )
    let reordered = [veryOldLowPriority, freshHighPriority].sortedByUrgency(
      now: Self.now,
      scorer: noPriorityWeightScorer
    )
    #expect(reordered.map(\.title) == ["old, low priority", "fresh, high priority"])
  }

  @Test("sort recomputes as the clock ticks, not from any stored order")
  func sortRecomputesOnTimeTick() {
    let recent = Action(
      title: "recent",
      priority: .low,
      createdAt: Self.now.addingTimeInterval(-1 * 86400)
    )
    let older = Action(
      title: "older",
      priority: .low,
      createdAt: Self.now.addingTimeInterval(-2 * 86400)
    )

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
      title: "due soon",
      dueDate: Self.now.addingTimeInterval(2 * 86400),
      createdAt: Self.now
    )
    let undated = Action(title: "undated", createdAt: Self.now)

    let sorted = [undated, dueSoon].sortedByUrgency(now: Self.now, scorer: scorer)
    #expect(sorted.map(\.title) == ["due soon", "undated"])
  }

  // MARK: DO-48 — planned-date three-phase term

  @Test("planned term is silent (zero magnitude) before the planned day")
  func plannedTermSilentBeforeDay() {
    let term = PlannedDateTerm()
    let plannedDate = Self.now.addingTimeInterval(5 * 86400)
    let action = Action(title: "future plan", plannedDate: plannedDate, createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(result.magnitude == 0)
    #expect(result.detail == "planned in 5 days")
  }

  @Test("planned term applies the flat base boost on the planned day, any time of day")
  func plannedTermBaseBoostOnDay() {
    let term = PlannedDateTerm(baseBoost: 3)
    // Later the same UTC calendar day as `Self.now` (13:46:40 UTC) — still
    // "on the day" despite `plannedDate` landing after `now`.
    let laterSameDay = Self.now.addingTimeInterval(6 * 3600)
    let action = Action(title: "today's plan", plannedDate: laterSameDay, createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(result.magnitude == 3)
    #expect(result.detail == "planned today")
  }

  @Test("planned term applies the base boost for the entire planned day, from its own start")
  func plannedTermBaseBoostFromStartOfDay() {
    let term = PlannedDateTerm(baseBoost: 3)
    // Earlier the same UTC calendar day — `now` has already passed the exact
    // `plannedDate` instant, but it's still that calendar day.
    let earlierSameDay = Self.now.addingTimeInterval(-6 * 3600)
    let action = Action(title: "today's plan", plannedDate: earlierSameDay, createdAt: Self.now)

    #expect(term.term(for: action, now: Self.now).magnitude == 3)
  }

  @Test("planned term grows monotonically for each day it recedes unfulfilled")
  func plannedTermGrowsAfterDay() {
    let term = PlannedDateTerm(baseBoost: 3, growthPerDayReceded: 0.5, cap: 100)
    let fiveDaysAgo = Self.now.addingTimeInterval(-5 * 86400)
    let tenDaysAgo = Self.now.addingTimeInterval(-10 * 86400)
    let fiveAction = Action(title: "5 days receded", plannedDate: fiveDaysAgo, createdAt: Self.now)
    let tenAction = Action(title: "10 days receded", plannedDate: tenDaysAgo, createdAt: Self.now)

    let fiveResult = term.term(for: fiveAction, now: Self.now)
    let tenResult = term.term(for: tenAction, now: Self.now)
    #expect(abs(fiveResult.magnitude - 5.5) < 0.0001)  // 3 + 0.5*5
    #expect(fiveResult.detail == "planned 5 days ago")
    #expect(tenResult.magnitude > fiveResult.magnitude)
  }

  @Test("planned term's receded growth is capped, however long it goes unfulfilled")
  func plannedTermGrowthIsCapped() {
    let term = PlannedDateTerm(baseBoost: 3, growthPerDayReceded: 0.5, cap: 10)
    let wayOverdue = Self.now.addingTimeInterval(-100 * 86400)
    let action = Action(title: "long-abandoned plan", plannedDate: wayOverdue, createdAt: Self.now)

    #expect(term.term(for: action, now: Self.now).magnitude == 10)
  }

  @Test("planned term contributes nothing when the action has no planned date")
  func plannedTermNoPlannedDate() {
    let term = PlannedDateTerm()
    let action = Action(title: "unplanned", createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(result.magnitude == 0)
    #expect(result.detail == "no planned date")
  }

  @Test("urgency is unchanged before the planned day, jumps on it, and grows after")
  func plannedTermThreePhaseAcceptance() {
    let scorer = UrgencyScorer.standard(planned: PlannedDateTerm(baseBoost: 5))
    let before = Action(
      title: "not yet",
      plannedDate: Self.now.addingTimeInterval(2 * 86400),
      createdAt: Self.now
    )
    let unplanned = Action(title: "no plan at all", createdAt: Self.now)
    let onDay = Action(title: "today", plannedDate: Self.now, createdAt: Self.now)
    let receded = Action(
      title: "slipped",
      plannedDate: Self.now.addingTimeInterval(-1 * 86400),
      createdAt: Self.now
    )

    // Silent: identical to an action with no planned date at all.
    #expect(scorer.score(for: before, now: Self.now) == scorer.score(for: unplanned, now: Self.now))
    // Jumps on the day.
    #expect(scorer.score(for: onDay, now: Self.now) > scorer.score(for: before, now: Self.now))
    // Grows further the day after.
    #expect(scorer.score(for: receded, now: Self.now) > scorer.score(for: onDay, now: Self.now))
  }

  // MARK: DO-44 — inbox/Triage urgency modifier

  @Test("triage modifier applies its coefficient while status is triage")
  func triageModifierAppliesInTriage() {
    let term = TriageModifierTerm(coefficient: 8)
    let action = Action(title: "captured", status: .triage, createdAt: Self.now)

    let result = term.term(for: action, now: Self.now)
    #expect(result.contribution == 8)
    #expect(result.detail == "in Triage — needs processing")
  }

  @Test("triage modifier is silent for every non-triage status") func triageModifierNonTriage() {
    let term = TriageModifierTerm(coefficient: 8)
    let statuses: [ActionStatusCategory] = [.backlog, .toDo, .done, .cancelled]

    for status in statuses {
      let action = Action(
        title: "filed",
        status: status,
        parent: .area(EntityID<Area>(rawValue: UUID())),
        createdAt: Self.now
      )
      let result = term.term(for: action, now: Self.now)
      #expect(result.contribution == 0, "status \(status) should not carry the triage modifier")
      #expect(result.detail == "not in Triage")
    }
  }

  @Test("the triage modifier's coefficient is configurable") func triageModifierConfigurable() {
    let defaultTerm = TriageModifierTerm()
    #expect(defaultTerm.coefficient == TriageModifierTerm.defaultCoefficient)

    let tuned = TriageModifierTerm(coefficient: 100)
    let action = Action(title: "captured", status: .triage, createdAt: Self.now)
    #expect(tuned.term(for: action, now: Self.now).contribution == 100)
  }

  @Test("a triage action ranks prominently against an equivalent non-triage one")
  func triageActionRanksProminently() {
    let scorer = UrgencyScorer.standard()
    let captured = Action(title: "just captured", status: .triage, createdAt: Self.now)
    let filed = Action(
      title: "filed, low priority",
      status: .toDo,
      parent: .area(EntityID<Area>(rawValue: UUID())),
      createdAt: Self.now
    )

    let sorted = [filed, captured].sortedByUrgency(now: Self.now, scorer: scorer)
    #expect(sorted.map(\.title) == ["just captured", "filed, low priority"])
  }

  // MARK: DO-45 — specific-node coefficient inheritance

  @Test("an action inherits its immediate parent area's coefficient")
  func inheritsFromImmediateParentArea() {
    let area = Area(title: "Health", createdAt: Self.now, urgencyCoefficient: 3)
    let action = Action(title: "Run", parent: .area(area.id), createdAt: Self.now)
    let context = UrgencyContext(action: action, areasByID: [area.id: area])

    let result = InheritanceTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 3)
    #expect(result.detail == "inherited from area Health (+3.0)")
  }

  @Test("an action inherits its immediate parent project's coefficient")
  func inheritsFromImmediateParentProject() {
    let project = Project(title: "Launch", createdAt: Self.now, urgencyCoefficient: 2.5)
    let action = Action(title: "Ship", parent: .project(project.id), createdAt: Self.now)
    let context = UrgencyContext(action: action, projectsByID: [project.id: project])

    let result = InheritanceTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 2.5)
    #expect(result.detail == "inherited from project Launch (+2.5)")
  }

  @Test("the max ancestor coefficient wins across a multi-level chain")
  func maxCombineAcrossMultiLevelChain() {
    // grandparent area (coefficient 1) — parent area (coefficient 5) — action.
    // The nearer, smaller coefficient must NOT win; max picks the farther,
    // larger one.
    let grandparent = Area(title: "Distant, high", createdAt: Self.now, urgencyCoefficient: 5)
    let parent = Area(
      title: "Near, low",
      parent: grandparent.id,
      createdAt: Self.now,
      urgencyCoefficient: 1
    )
    let action = Action(title: "Leaf", parent: .area(parent.id), createdAt: Self.now)
    let context = UrgencyContext(
      action: action,
      areasByID: [parent.id: parent, grandparent.id: grandparent]
    )

    let result = InheritanceTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 5)
    #expect(result.detail == "inherited from area Distant, high (+5.0)")
  }

  @Test("a project-then-area chain combines coefficients from both kinds")
  func combinesAcrossProjectAndAreaChain() {
    let area = Area(title: "Health", createdAt: Self.now, urgencyCoefficient: 2)
    let project = Project(
      title: "Marathon training",
      parent: .area(area.id),
      createdAt: Self.now,
      urgencyCoefficient: 6
    )
    let action = Action(title: "Long run", parent: .project(project.id), createdAt: Self.now)
    let context = UrgencyContext(
      action: action,
      areasByID: [area.id: area],
      projectsByID: [project.id: project]
    )

    let result = InheritanceTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 6)
    #expect(result.detail == "inherited from project Marathon training (+6.0)")
  }

  @Test("ties under max-combine break toward the nearest ancestor")
  func tiesBreakTowardNearestAncestor() {
    let grandparent = Area(title: "Distant", createdAt: Self.now, urgencyCoefficient: 4)
    let parent = Area(
      title: "Near",
      parent: grandparent.id,
      createdAt: Self.now,
      urgencyCoefficient: 4
    )
    let action = Action(title: "Leaf", parent: .area(parent.id), createdAt: Self.now)
    let context = UrgencyContext(
      action: action,
      areasByID: [parent.id: parent, grandparent.id: grandparent]
    )

    let result = InheritanceTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 4)
    #expect(result.detail == "inherited from area Near (+4.0)")
  }

  @Test("no inherited coefficient when no ancestor has one set")
  func noInheritedCoefficientWhenNoneSet() {
    let area = Area(title: "Health", createdAt: Self.now)  // urgencyCoefficient defaults nil
    let action = Action(title: "Run", parent: .area(area.id), createdAt: Self.now)
    let context = UrgencyContext(action: action, areasByID: [area.id: area])

    let result = InheritanceTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 0)
    #expect(result.detail == "no inherited coefficient")
  }

  @Test("a Triage action with no parent inherits nothing") func noParentInheritsNothing() {
    let action = Action(title: "Bare capture", createdAt: Self.now)
    let context = UrgencyContext(action: action)

    let result = InheritanceTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 0)
  }

  @Test("a corrupt cycle in the chain does not hang the walk") func cycleDoesNotHang() {
    // Two projects that (illegally, per the mutation layer's invariants)
    // point at each other. The walk must stop, not loop forever.
    let idA = EntityID<Project>(rawValue: UUID())
    let idB = EntityID<Project>(rawValue: UUID())
    let projectA = Project(
      id: idA,
      title: "A",
      parent: .project(idB),
      createdAt: Self.now,
      urgencyCoefficient: 1
    )
    let projectB = Project(
      id: idB,
      title: "B",
      parent: .project(idA),
      createdAt: Self.now,
      urgencyCoefficient: 2
    )
    let action = Action(title: "Cycled", parent: .project(idA), createdAt: Self.now)
    let context = UrgencyContext(action: action, projectsByID: [idA: projectA, idB: projectB])

    let result = InheritanceTerm().term(for: context, now: Self.now)
    // Both coefficients were seen before the cycle guard stopped the walk;
    // max still picks correctly rather than hanging or crashing.
    #expect(result.contribution == 2)
  }

  @Test("setting a coefficient on an ancestor raises the descendant action's total urgency")
  func inheritanceRaisesTotalUrgency() {
    let scorer = UrgencyScorer.standard()
    let area = Area(title: "Health", createdAt: Self.now, urgencyCoefficient: 3)
    let uncoefficiented = Area(title: "Unweighted", createdAt: Self.now)
    let boosted = Action(
      title: "boosted",
      status: .toDo,
      parent: .area(area.id),
      createdAt: Self.now
    )
    let plain = Action(
      title: "plain",
      status: .toDo,
      parent: .area(uncoefficiented.id),
      createdAt: Self.now
    )
    let context = UrgencyContext(
      action: boosted,
      areasByID: [area.id: area, uncoefficiented.id: uncoefficiented]
    )
    let plainContext = UrgencyContext(
      action: plain,
      areasByID: [area.id: area, uncoefficiented.id: uncoefficiented]
    )

    #expect(
      scorer.score(for: context, now: Self.now) > scorer.score(for: plainContext, now: Self.now)
    )
  }

  // MARK: DO-47 — per-tag coefficient term

  @Test("tag term sums every contributing tag's coefficient") func tagTermSumsCoefficients() {
    let phone = Tag(name: "@phone", coefficient: 1.5, createdAt: Self.now)
    let errands = Tag(name: "@errands", coefficient: 0.5, createdAt: Self.now)
    let action = Action(title: "Call the bank", createdAt: Self.now)
    let context = UrgencyContext(
      action: action,
      tagsByID: [phone.id: phone, errands.id: errands],
      tagMemberships: [
        TagMembership(actionID: action.id, tagID: phone.id, createdAt: Self.now),
        TagMembership(actionID: action.id, tagID: errands.id, createdAt: Self.now),
      ]
    )

    let result = TagCoefficientTerm().term(for: context, now: Self.now)
    #expect(abs(result.contribution - 2) < 0.0001)
    #expect(result.detail == "@errands +0.5, @phone +1.5")
  }

  @Test("tag term's breakdown names every contributing tag, sorted for determinism")
  func tagTermBreakdownOrderIsDeterministic() {
    // Names inserted out of alphabetical order — the breakdown must still
    // read alphabetically regardless of dictionary/array iteration order.
    let zebra = Tag(name: "@zebra", coefficient: 1, createdAt: Self.now)
    let apple = Tag(name: "@apple", coefficient: 1, createdAt: Self.now)
    let action = Action(title: "Multi-tagged", createdAt: Self.now)
    let context = UrgencyContext(
      action: action,
      tagsByID: [zebra.id: zebra, apple.id: apple],
      tagMemberships: [
        TagMembership(actionID: action.id, tagID: zebra.id, createdAt: Self.now),
        TagMembership(actionID: action.id, tagID: apple.id, createdAt: Self.now),
      ]
    )

    let result = TagCoefficientTerm().term(for: context, now: Self.now)
    #expect(result.detail == "@apple +1.0, @zebra +1.0")
  }

  @Test("a zero-coefficient tag contributes nothing and is not named in the breakdown")
  func zeroCoefficientTagDoesNotContribute() {
    let unweighted = Tag(name: "@someday", coefficient: 0, createdAt: Self.now)
    let action = Action(title: "Filed away", createdAt: Self.now)
    let context = UrgencyContext(
      action: action,
      tagsByID: [unweighted.id: unweighted],
      tagMemberships: [
        TagMembership(actionID: action.id, tagID: unweighted.id, createdAt: Self.now)
      ]
    )

    let result = TagCoefficientTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 0)
    #expect(result.detail == "no tags")
  }

  @Test("tag term contributes nothing for an action with no tag memberships") func tagTermNoTags() {
    let action = Action(title: "Untagged", createdAt: Self.now)
    let result = TagCoefficientTerm().term(for: UrgencyContext(action: action), now: Self.now)
    #expect(result.contribution == 0)
    #expect(result.detail == "no tags")
  }

  @Test("an unwired context (no tag maps resolved) is a normal, crash-free state")
  func tagTermUnwiredContextIsSafe() {
    // The bare-`Action` overload never supplies tagsByID/tagMemberships —
    // mirrors every other ancestor-map consumer's "unwired caller" contract.
    let action = Action(title: "Bare", createdAt: Self.now)
    #expect(TagCoefficientTerm().term(for: action, now: Self.now).contribution == 0)
  }

  @Test("a weighted tag raises total urgency over an otherwise-identical untagged action")
  func tagRaisesTotalUrgency() {
    let scorer = UrgencyScorer.standard()
    let weighted = Tag(name: "@urgent", coefficient: 10, createdAt: Self.now)
    let tagged = Action(title: "tagged", status: .toDo, createdAt: Self.now)
    let untagged = Action(title: "untagged", status: .toDo, createdAt: Self.now)
    let taggedContext = UrgencyContext(
      action: tagged,
      tagsByID: [weighted.id: weighted],
      tagMemberships: [TagMembership(actionID: tagged.id, tagID: weighted.id, createdAt: Self.now)]
    )
    let untaggedContext = UrgencyContext(action: untagged)

    #expect(
      scorer.score(for: taggedContext, now: Self.now)
        > scorer.score(for: untaggedContext, now: Self.now)
    )
  }

  // MARK: DO-46 — blocking-status coefficient term

  @Test("the blocking term is silent when the action blocks nothing")
  func blockingTermSilentWhenNotBlocking() {
    let action = Action(title: "Idle", createdAt: Self.now)
    let result = BlockingTerm().term(for: UrgencyContext(action: action), now: Self.now)
    #expect(result.contribution == 0)
    #expect(result.detail == "not blocking anything")
  }

  @Test("direct case: an action blocking a live, non-terminal action earns the boost")
  func blockingTermDirectActionTarget() {
    let target = Action(title: "Waiting", status: .toDo, createdAt: Self.now)
    let blocker = Action(title: "Blocker", createdAt: Self.now)
    let context = UrgencyContext(
      action: blocker,
      actionsByID: [target.id: target],
      blocksLinks: [
        BlocksLink(from: .action(blocker.id), to: .action(target.id), createdAt: Self.now)
      ]
    )

    let result = BlockingTerm(coefficient: 5).term(for: context, now: Self.now)
    #expect(result.contribution == 5)
    #expect(result.detail == "blocking Action Waiting")
  }

  @Test("direct case: an action blocking a live project earns the boost")
  func blockingTermDirectProjectTarget() {
    let targetProject = Project(title: "Migration", status: .active, createdAt: Self.now)
    let blocker = Action(title: "Prereq", createdAt: Self.now)
    let context = UrgencyContext(
      action: blocker,
      projectsByID: [targetProject.id: targetProject],
      blocksLinks: [
        BlocksLink(from: .action(blocker.id), to: .project(targetProject.id), createdAt: Self.now)
      ]
    )

    let result = BlockingTerm().term(for: context, now: Self.now)
    #expect(result.magnitude == 1)
    #expect(result.detail == "blocking Project Migration")
  }

  @Test("direct case: multiple blocked targets are joined in deterministic sorted order")
  func blockingTermDirectMultipleTargetsSorted() {
    let zebra = Action(title: "Zebra task", status: .toDo, createdAt: Self.now)
    let apple = Action(title: "Apple task", status: .toDo, createdAt: Self.now)
    let blocker = Action(title: "Blocker", createdAt: Self.now)
    let context = UrgencyContext(
      action: blocker,
      actionsByID: [zebra.id: zebra, apple.id: apple],
      blocksLinks: [
        // Deliberately inserted in "wrong" (reverse-alphabetical) order to
        // prove the output doesn't just mirror input/fetch order.
        BlocksLink(from: .action(blocker.id), to: .action(zebra.id), createdAt: Self.now),
        BlocksLink(from: .action(blocker.id), to: .action(apple.id), createdAt: Self.now),
      ]
    )

    let result = BlockingTerm().term(for: context, now: Self.now)
    #expect(result.detail == "blocking Action Apple task, Action Zebra task")
  }

  @Test("blocking a terminal (done) action no longer earns the boost")
  func blockingTermIgnoresTerminalTarget() {
    let doneTarget = Action(title: "Already done", status: .done, createdAt: Self.now)
    let blocker = Action(title: "Blocker", createdAt: Self.now)
    let context = UrgencyContext(
      action: blocker,
      actionsByID: [doneTarget.id: doneTarget],
      blocksLinks: [
        BlocksLink(from: .action(blocker.id), to: .action(doneTarget.id), createdAt: Self.now)
      ]
    )

    let result = BlockingTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 0)
    #expect(result.detail == "not blocking anything")
  }

  @Test(
    "blocking a target missing from actionsByID (tombstoned/unsynced) no longer earns the boost"
  ) func blockingTermIgnoresMissingTarget() {
    let blocker = Action(title: "Blocker", createdAt: Self.now)
    let context = UrgencyContext(
      action: blocker,
      blocksLinks: [
        BlocksLink(
          from: .action(blocker.id),
          to: .action(EntityID<Action>(rawValue: UUID())),
          createdAt: Self.now
        )
      ]
    )

    let result = BlockingTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 0)
  }

  @Test("propagated case: a blocking project's available action inherits the boost")
  func blockingTermPropagatesFromBlockingProject() {
    let target = Action(title: "Downstream", status: .toDo, createdAt: Self.now)
    let blockingProject = Project(title: "Migration", status: .active, createdAt: Self.now)
    let action = Action(
      title: "Do the work",
      status: .toDo,
      parent: .project(blockingProject.id),
      createdAt: Self.now
    )
    let context = UrgencyContext(
      action: action,
      projectsByID: [blockingProject.id: blockingProject],
      actionsByID: [target.id: target],
      blocksLinks: [
        BlocksLink(from: .project(blockingProject.id), to: .action(target.id), createdAt: Self.now)
      ]
    )

    let result = BlockingTerm(coefficient: 5).term(for: context, now: Self.now)
    #expect(result.contribution == 5)
    #expect(result.detail == "blocking Project Migration, which blocks Action Downstream (+5.0)")
  }

  @Test("propagated case: multiple blocked targets are joined in deterministic sorted order")
  func blockingTermPropagatedMultipleTargetsSorted() {
    let zebra = Action(title: "Zebra task", status: .toDo, createdAt: Self.now)
    let apple = Action(title: "Apple task", status: .toDo, createdAt: Self.now)
    let blockingProject = Project(title: "Migration", status: .active, createdAt: Self.now)
    let action = Action(
      title: "Do the work",
      status: .toDo,
      parent: .project(blockingProject.id),
      createdAt: Self.now
    )
    let context = UrgencyContext(
      action: action,
      projectsByID: [blockingProject.id: blockingProject],
      actionsByID: [zebra.id: zebra, apple.id: apple],
      blocksLinks: [
        // Deliberately inserted in "wrong" (reverse-alphabetical) order to
        // prove the output doesn't just mirror input/fetch order.
        BlocksLink(from: .project(blockingProject.id), to: .action(zebra.id), createdAt: Self.now),
        BlocksLink(from: .project(blockingProject.id), to: .action(apple.id), createdAt: Self.now),
      ]
    )

    let result = BlockingTerm(coefficient: 5).term(for: context, now: Self.now)
    #expect(
      result.detail
        == "blocking Project Migration, which blocks Action Apple task, Action Zebra task (+5.0)"
    )
  }

  @Test("propagated case: reaches transitively through a nested sub-project")
  func blockingTermPropagatesThroughSubProject() {
    let target = Action(title: "Downstream", status: .toDo, createdAt: Self.now)
    let topProject = Project(title: "Top", status: .active, createdAt: Self.now)
    let subProject = Project(
      title: "Sub",
      status: .active,
      parent: .project(topProject.id),
      createdAt: Self.now
    )
    let action = Action(
      title: "Leaf work",
      status: .toDo,
      parent: .project(subProject.id),
      createdAt: Self.now
    )
    let context = UrgencyContext(
      action: action,
      projectsByID: [topProject.id: topProject, subProject.id: subProject],
      actionsByID: [target.id: target],
      blocksLinks: [
        BlocksLink(from: .project(topProject.id), to: .action(target.id), createdAt: Self.now)
      ]
    )

    let result = BlockingTerm().term(for: context, now: Self.now)
    #expect(result.magnitude == 1)
    #expect(result.detail.contains("blocking Project Top, which blocks Action Downstream"))
  }

  @Test(
    "propagated case: gated on the action itself being available — a deferred descendant does not inherit the boost"
  ) func blockingTermPropagationRequiresAvailability() {
    let target = Action(title: "Downstream", status: .toDo, createdAt: Self.now)
    let blockingProject = Project(title: "Migration", status: .active, createdAt: Self.now)
    let futureDefer = Self.now.addingTimeInterval(5 * 86400)
    let deferredAction = Action(
      title: "Not yet",
      status: .toDo,
      parent: .project(blockingProject.id),
      deferDate: futureDefer,
      createdAt: Self.now
    )
    let context = UrgencyContext(
      action: deferredAction,
      projectsByID: [blockingProject.id: blockingProject],
      actionsByID: [target.id: target],
      blocksLinks: [
        BlocksLink(from: .project(blockingProject.id), to: .action(target.id), createdAt: Self.now)
      ]
    )

    let result = BlockingTerm().term(for: context, now: Self.now)
    #expect(result.contribution == 0)
    #expect(result.detail == "not blocking anything")
  }

  @Test("direct wins over propagated when both apply") func blockingTermDirectWinsOverPropagated() {
    let directTarget = Action(title: "Directly blocked", status: .toDo, createdAt: Self.now)
    let propagatedTarget = Action(title: "Propagated target", status: .toDo, createdAt: Self.now)
    let blockingProject = Project(title: "Migration", status: .active, createdAt: Self.now)
    let action = Action(
      title: "Do both",
      status: .toDo,
      parent: .project(blockingProject.id),
      createdAt: Self.now
    )
    let context = UrgencyContext(
      action: action,
      projectsByID: [blockingProject.id: blockingProject],
      actionsByID: [directTarget.id: directTarget, propagatedTarget.id: propagatedTarget],
      blocksLinks: [
        BlocksLink(from: .action(action.id), to: .action(directTarget.id), createdAt: Self.now),
        BlocksLink(
          from: .project(blockingProject.id),
          to: .action(propagatedTarget.id),
          createdAt: Self.now
        ),
      ]
    )

    let result = BlockingTerm().term(for: context, now: Self.now)
    #expect(result.detail == "blocking Action Directly blocked")
  }

  @Test("a blocking action outranks an otherwise-identical non-blocker")
  func blockingActionOutranksNonBlocker() {
    let scorer = UrgencyScorer.standard()
    let target = Action(title: "Downstream", status: .toDo, createdAt: Self.now)
    let blocker = Action(title: "blocker", status: .toDo, createdAt: Self.now)
    let idle = Action(title: "idle", status: .toDo, createdAt: Self.now)
    let blockerContext = UrgencyContext(
      action: blocker,
      actionsByID: [target.id: target],
      blocksLinks: [
        BlocksLink(from: .action(blocker.id), to: .action(target.id), createdAt: Self.now)
      ]
    )
    let idleContext = UrgencyContext(action: idle)

    #expect(
      scorer.score(for: blockerContext, now: Self.now)
        > scorer.score(for: idleContext, now: Self.now)
    )
  }

  @Test("the blocking coefficient defaults to BlockingTerm.defaultCoefficient")
  func blockingTermDefaultCoefficient() {
    #expect(BlockingTerm().coefficient == BlockingTerm.defaultCoefficient)
  }

  @Test("equal scores break ties deterministically by id") func tiesBreakById() {
    let a = Action(
      id: EntityID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()),
      title: "a",
      createdAt: Self.now
    )
    let b = Action(
      id: EntityID(rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()),
      title: "b",
      createdAt: Self.now
    )

    let sorted = [b, a].sortedByUrgency(now: Self.now)
    #expect(sorted.map(\.id) == [a.id, b.id])
  }
}
