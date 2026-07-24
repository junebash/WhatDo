import Dependencies
import DependenciesTestSupport
import Foundation
import SharedModels
import Testing
import UrgencyEngine

@testable import AppFeature

/// Pure ``UrgencyLedger``/``LedgerRow`` tests — no database, no
/// ``ActionFieldsModel``. DO-33's model-first requirement is that the
/// ledger's actual row/total logic be testable from records+context+now
/// alone; these tests prove exactly that boundary, ahead of the DB-backed
/// wiring tests in ActionFieldsModelTests.swift. The suite still fixes
/// `\.uuid`/`\.date` (mirroring every other suite in this test target) only
/// because ``SharedModels/Action/init(...)``'s defaulted `id`/`createdAt`
/// read those dependencies — this suite reads no other ambient state.
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000)))
) struct UrgencyLedgerTests {
  private static let now = Date(timeIntervalSince1970: 1_000_000)

  @Test("rows enumerate every scorer term dynamically, in scorer order — no hardcoded term list")
  func rowsEnumerateEveryTermInOrder() {
    let action = Action(title: "Ledger action", status: .toDo, priority: .high)
    let scorer = UrgencyScorer.standard()
    let context = UrgencyContext(action: action)

    let ledger = UrgencyLedger(context: context, now: Self.now, scorer: scorer)

    // Reflects `scorer.termProviders`' current membership/order, not a
    // second, independently-maintained list of term names — if a term is
    // added to `.standard()` (tag/blocking, landing in a parallel worktree
    // as of this ticket), this count and order test should be updated to
    // match, but nothing in `UrgencyLedger` itself needs to change for that
    // new term's row to appear.
    #expect(
      ledger.rows.map(\.term.name) == [
        "priority", "age", "due", "planned", "triage", "inheritance", "tags", "blocking",
      ]
    )
  }

  @Test("total is read from UrgencyScorer.score(for:now:), not re-summed from rows")
  func totalMatchesScorerScore() {
    let action = Action(
      title: "Ledger action",
      status: .toDo,
      priority: .high,
      dueDate: Self.now.addingTimeInterval(3 * 86400)
    )
    let scorer = UrgencyScorer.standard()
    let context = UrgencyContext(action: action)

    let ledger = UrgencyLedger(context: context, now: Self.now, scorer: scorer)

    #expect(ledger.total == scorer.score(for: context, now: Self.now))
    // Today `score` and `Σ contribution` are definitionally the same
    // computation, so this also incidentally holds — but `total`'s value
    // above is asserted against the scorer's own method, not derived here.
    #expect(ledger.total == ledger.rows.reduce(0) { $0 + $1.contribution })
  }

  @Test("a term with zero contribution still produces a row, flagged isZero, not filtered out")
  func zeroContributionRowsAreKeptAndFlagged() throws {
    // A fresh To Do action with no due date, no planned date, priority
    // .none: `due`/`planned` both score 0 by design ("no due date"/"no
    // planned date"), and `priority` scores 0 too (defaultCoefficients[.none]
    // == 0) — three good zero-magnitude/zero-coefficient rows to prove
    // "show it anyway, dimmed" rather than "hide it."
    let action = Action(title: "Bare action", status: .toDo, priority: .none, createdAt: Self.now)
    let ledger = UrgencyLedger(
      context: UrgencyContext(action: action),
      now: Self.now,
      scorer: .standard()
    )

    let due = try #require(ledger.rows.first { $0.term.name == "due" })
    #expect(due.isZero)
    #expect(due.detail == "no due date")

    let planned = try #require(ledger.rows.first { $0.term.name == "planned" })
    #expect(planned.isZero)
    #expect(planned.detail == "no planned date")

    let priority = try #require(ledger.rows.first { $0.term.name == "priority" })
    #expect(priority.isZero)

    // Age accrues from `createdAt` (no defer date); at `now == createdAt`
    // it's exactly zero too — one more real zero-magnitude row.
    let age = try #require(ledger.rows.first { $0.term.name == "age" })
    #expect(age.isZero)
  }

  @Test("a non-zero contribution is not flagged isZero, and label is the capitalized term name")
  func nonZeroRowIsNotFlaggedAndLabelIsGeneric() throws {
    let action = Action(title: "Triage capture", status: .triage)
    let ledger = UrgencyLedger(
      context: UrgencyContext(action: action),
      now: Self.now,
      scorer: .standard()
    )

    let triage = try #require(ledger.rows.first { $0.term.name == "triage" })
    #expect(!triage.isZero)
    #expect(triage.contribution == TriageModifierTerm.defaultCoefficient)
    // Generic `.capitalized` derivation, not a per-term switch statement —
    // proves the label isn't hand-maintained per term name.
    #expect(triage.label == "Triage")
  }

  @Test(
    "a sub-0.05 contribution — invisible at the ledger's one-decimal display precision — is still flagged isZero, so it dims like a genuinely-zero row instead of rendering full-opacity text indistinguishable from one"
  ) func subDisplayThresholdContributionIsFlaggedZero() {
    let row = LedgerRow(
      term: UrgencyTerm(name: "due", coefficient: 0.5, magnitude: 0.075, detail: "due in 13.9 days")
    )
    // 0.5 * 0.075 == 0.0375, which rounds to "0.0" at the display's one
    // decimal place but is not the exact-zero `contribution == 0` the old
    // check required.
    #expect(row.contribution == 0.0375)
    #expect(row.isZero)
  }
}
