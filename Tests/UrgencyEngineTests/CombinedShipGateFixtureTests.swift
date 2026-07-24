import Dependencies
import DependenciesTestSupport
import Foundation
import SharedModels
import SharedUtilities
import Testing

@testable import UrgencyEngine

/// DO-96: the P9 ship-gate proof. One headless fixture combining every
/// urgency-relevant feature P9 landed — a blocks-chain (DO-46, including its
/// project→available-action propagation), a deferred item whose age accrues
/// from its (past) defer date rather than its creation date (DO-44's
/// ``AgeTerm`` nuance), specific-node inherited coefficients (DO-45), and
/// per-tag coefficients (DO-47) — into a single scored action, then asserts
/// both the total and **every** per-term contribution (by term `name`, not
/// array position, so the assertions survive ``UrgencyScorer/termProviders``
/// reordering).
///
/// This is the proof the ledger UI (DO-33, a sibling work item) is meant to
/// trust: every number below is hand-computed from the term formulas
/// documented on each type in `UrgencyEngine.swift`/`Availability.swift`, not
/// copied from a run of the code, so a future regression that silently
/// changes a formula fails this fixture rather than only a snapshot.
///
/// PRD §8.3 states the term *formulas* and the combine rules but does not
/// itself table concrete worked numbers — the "worked examples" this ticket
/// hand-verifies against are those formulas applied to this scenario's
/// concrete inputs, with every design-time knob (T-DUE/T-PD/T-INB/T-BLOCK,
/// PRD §11/§12) **pinned explicitly** below rather than left at
/// ``UrgencyScorer/standard(priority:age:due:planned:triage:inheritance:tags:)``'s
/// defaults, so a future DO-104 retune cannot silently change what this
/// fixture asserts. See ``pinnedScorer`` for the knob→value mapping.
@Suite(
  "DO-96 combined ship-gate fixture",
  .dependency(\.uuid, .incrementing),
  // Every entity/link/membership constructor below relies on its default
  // `createdAt: Date = currentDate()` rather than threading an explicit
  // timestamp through every call site — pinning `\.date` here is what makes
  // that safe and deterministic (mirrors `AvailabilityTests`'s idiom). A
  // literal, not `Self.now`/`CombinedShipGateFixtureTests.now`: referencing
  // the type being defined from inside its own `@Suite` argument list is a
  // circular reference the macro cannot resolve.
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000)))
) struct CombinedShipGateFixtureTests {
  /// 1970-01-12 13:46:40 UTC — the same anchor `UrgencyEngineTests`/
  /// `AvailabilityTests` use. Deliberately mid-afternoon UTC, not midnight:
  /// every date below is offset from this instant by a whole number of days,
  /// so each stays on the *same* wall-clock time of day, which keeps
  /// `PlannedDateTerm`'s UTC-Gregorian day-boundary arithmetic (`now`'s day
  /// vs. `plannedDate`'s day) unambiguous — no offset lands within a few
  /// hours of a UTC midnight crossing.
  static let now = Date(timeIntervalSince1970: 1_000_000)

  /// The scorer under test, with **every** term's coefficient pinned to an
  /// explicit value rather than left at `.standard()`'s own defaults. Two
  /// term kinds have no coefficient parameter at all — ``InheritanceTerm``
  /// and ``TagCoefficientTerm`` — because their entire "coefficient" is
  /// carried on the synced entity (``Area/urgencyCoefficient``/
  /// ``Project/urgencyCoefficient``, ``Tag/coefficient``) rather than the
  /// term itself; those are pinned instead on the `health`/`marathon`/tag
  /// fixtures below.
  ///
  /// Knob → PRD §11/§12 placeholder mapping (values match each term's own
  /// `default*` constant at the time of writing, restated literally here so
  /// a future DO-104 retune of those defaults cannot silently change this
  /// fixture's expected numbers):
  /// - `priority`: `PriorityTerm.defaultCoefficients` (`.high` = 6)
  /// - `age`: 0.1 / day (no named placeholder — locked shape, PRD §8.3
  ///   Q-AGE)
  /// - `due`: T-DUE — coefficient 0.5, 14-day horizon
  /// - `planned`: T-PD — coefficient 1, base boost 3, growth 0.5/day, cap 10
  /// - `triage`: T-INB — coefficient 8 (silent here; the fixture action is
  ///   `.toDo`, not Triage)
  /// - `blocking`: T-BLOCK — coefficient 5
  static let pinnedScorer = UrgencyScorer.standard(
    priority: PriorityTerm(coefficients: PriorityTerm.defaultCoefficients),
    age: AgeTerm(coefficientPerDay: 0.1),
    due: DueDateTerm(coefficient: 0.5, horizonDays: 14),
    planned: PlannedDateTerm(coefficient: 1, baseBoost: 3, growthPerDayReceded: 0.5, cap: 10),
    triage: TriageModifierTerm(coefficient: 8),
    inheritance: InheritanceTerm(),
    tags: TagCoefficientTerm(),
    blocking: BlockingTerm(coefficient: 5)
  )

  @Test(
    "combined blocks-chain + deferred item + inherited coefficient + tags: total and every per-term contribution"
  ) func shipGateFixture() throws {
    // MARK: Entity graph
    //
    // Area "Health" (+3.0 inherited coefficient)
    //   └─ Project "Marathon Training" (Active, blocks → "Sign the race waiver")
    //        ├─ Action "Long run" — THE SCORED ACTION
    //        ├─ Action "Sign the race waiver" — the blocked-chain target
    //        └─ Action "Buy new running shoes" — future-deferred sibling,
    //             proves DO-46's propagation is gated on availability.
    let health = Area(title: "Health", urgencyCoefficient: 3)
    let marathon = Project(title: "Marathon Training", status: .active, parent: .area(health.id))
    // No `urgencyCoefficient` of its own — InheritanceTerm must climb past
    // this node to find the area's 3.0.

    let waiver = Action(title: "Sign the race waiver", status: .toDo, parent: .project(marathon.id))
    // Live (`.toDo`) and non-terminal, so it counts as an active blocked
    // target (`Availability.countsAsActiveBlocker`).

    let phone = Tag(name: "@phone", coefficient: 1.5)
    let errands = Tag(name: "@errands", coefficient: 0.5)
    // A carried-but-unweighted tag: proves TagCoefficientTerm sums it as a
    // harmless zero and omits it from the breakdown, rather than merely
    // "happening" not to carry one at all.
    let someday = Tag(name: "@someday", coefficient: 0)

    let longRun = Action(
      title: "Long run",
      status: .toDo,
      priority: .high,
      parent: .project(marathon.id),
      // Due in 3 days: within DueDateTerm's 14-day horizon, still ramping.
      dueDate: Self.now.addingTimeInterval(3 * 86400),
      // Available 6 days ago: AgeTerm accrues from this date, not `createdAt`
      // (DO-44's "available N days ago, never created N days ago").
      deferDate: Self.now.addingTimeInterval(-6 * 86400),
      // Planned 1 day ago: phase 3 (receded, growing) of PlannedDateTerm.
      plannedDate: Self.now.addingTimeInterval(-1 * 86400),
      // Created well before its defer date — if AgeTerm ever regressed to
      // reading `createdAt` instead of `deferDate`, this would silently
      // inflate the age contribution far past the fixture's expected 0.6.
      createdAt: Self.now.addingTimeInterval(-20 * 86400)
    )

    let shoes = Action(
      title: "Buy new running shoes",
      status: .toDo,
      parent: .project(marathon.id),
      deferDate: Self.now.addingTimeInterval(5 * 86400)
    )

    let blocksLink = BlocksLink(from: .project(marathon.id), to: .action(waiver.id))

    let tagMemberships = [
      TagMembership(actionID: longRun.id, tagID: phone.id),
      TagMembership(actionID: longRun.id, tagID: errands.id),
      TagMembership(actionID: longRun.id, tagID: someday.id),
    ]

    let sharedMaps = (
      areasByID: [health.id: health], projectsByID: [marathon.id: marathon],
      actionsByID: [waiver.id: waiver, shoes.id: shoes, longRun.id: longRun],
      blocksLinks: [blocksLink],
      tagsByID: [phone.id: phone, errands.id: errands, someday.id: someday]
    )

    let longRunContext = UrgencyContext(
      action: longRun,
      areasByID: sharedMaps.areasByID,
      projectsByID: sharedMaps.projectsByID,
      actionsByID: sharedMaps.actionsByID,
      blocksLinks: sharedMaps.blocksLinks,
      tagsByID: sharedMaps.tagsByID,
      tagMemberships: tagMemberships
    )

    // MARK: Per-term contributions (every term, asserted by name)

    let breakdown = Self.pinnedScorer.terms(for: longRunContext, now: Self.now)
    let byName = Dictionary(uniqueKeysWithValues: breakdown.map { ($0.name, $0) })
    #expect(breakdown.count == 8, "every landed P9 term must be present in the breakdown")

    // priority: .high → PriorityTerm.defaultCoefficients[.high] (6) × 1.
    let priority = try #require(byName["priority"])
    #expect(priority.contribution == 6)
    #expect(priority.detail == "priority: high")

    // age: available 6 days ago × 0.1/day.
    let age = try #require(byName["age"])
    #expect(abs(age.contribution - 0.6) < 0.0001)
    #expect(age.detail == "available 6 days ago")

    // due: 3 days out, within the 14-day horizon → magnitude 14-3=11, ×0.5.
    let due = try #require(byName["due"])
    #expect(abs(due.contribution - 5.5) < 0.0001)
    #expect(due.detail == "due in 3 days")

    // planned: 1 day receded → magnitude 3 + 0.5×1 = 3.5, ×1.
    let planned = try #require(byName["planned"])
    #expect(abs(planned.contribution - 3.5) < 0.0001)
    #expect(planned.detail == "planned 1 day ago")

    // triage: status is .toDo, not .triage → silent.
    let triage = try #require(byName["triage"])
    #expect(triage.contribution == 0)
    #expect(triage.detail == "not in Triage")

    // inheritance: Marathon carries no coefficient of its own: the walk
    // climbs past it to Health's +3.0.
    let inheritance = try #require(byName["inheritance"])
    #expect(inheritance.contribution == 3)
    #expect(inheritance.detail == "inherited from area Health (+3.0)")

    // tags: @errands (0.5) + @phone (1.5) = 2.0; @someday (0) is summed
    // harmlessly but omitted from the trace (sorted alphabetically).
    let tags = try #require(byName["tags"])
    #expect(abs(tags.contribution - 2) < 0.0001)
    #expect(tags.detail == "@errands +0.5, @phone +1.5")

    // blocking: Long run's own ancestor project (Marathon, its *immediate*
    // parent) blocks Waiver — a live, non-terminal action — and Long run is
    // itself available (defer has passed, unblocked, every ancestor
    // Active/unblocked), so the propagated boost applies: coefficient 5 × 1.
    let blocking = try #require(byName["blocking"])
    #expect(blocking.contribution == 5)
    #expect(
      blocking.detail
        == "blocking Project Marathon Training, which blocks Action Sign the race waiver (+5.0)"
    )

    // MARK: Total
    //
    // 6.0 (priority) + 0.6 (age) + 5.5 (due) + 3.5 (planned) + 0 (triage)
    // + 3.0 (inheritance) + 2.0 (tags) + 5.0 (blocking) = 25.6
    let total = Self.pinnedScorer.score(for: longRunContext, now: Self.now)
    #expect(abs(total - 25.6) < 0.0001)

    // MARK: The DO-46 availability gate, sharpened
    //
    // "Buy new running shoes" sits under the identical blocking project
    // (Marathon) but is deferred 5 days into the future — not yet available.
    // The ticket's literal wording ("propagates to the project's *available*
    // actions") must exclude it: this is the fixture's proof that the gate
    // is live, not merely present in the term's source.
    let shoesContext = UrgencyContext(
      action: shoes,
      areasByID: sharedMaps.areasByID,
      projectsByID: sharedMaps.projectsByID,
      actionsByID: sharedMaps.actionsByID,
      blocksLinks: sharedMaps.blocksLinks
    )
    let shoesBlocking = BlockingTerm(coefficient: 5).term(for: shoesContext, now: Self.now)
    #expect(shoesBlocking.contribution == 0)
    #expect(shoesBlocking.detail == "not blocking anything")
  }
}
