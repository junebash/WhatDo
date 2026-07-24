// Ledger.swift
//
// DO-33: the UrgencyLedger — the PRD §8.3/§10 "show its work" trust
// mechanism, and, per the PRD, mandatory for ship (Q-BREAK: an engage row
// shows only the action's total urgency; the full term-by-term breakdown
// lives in a detail view one tap away). This file is that detail view's
// model and rendering.
//
// ``UrgencyLedger`` is a pure projection over ``UrgencyEngine/UrgencyScorer``:
// given a resolved context, a clock reading, and the scorer already in use
// elsewhere, it derives an ordered row per term plus the total. `total`
// comes from ``UrgencyScorer/score(for:now:)`` directly — never re-summed
// from `rows` here — so the ledger can't silently drift from whatever number
// a total-only caller (``ListFeature/ListModel/urgency(for:)``, the number
// shown on the engage row that opened this ledger) computes for the same
// context/scorer/now; both paths terminate in the identical scorer call.
// Rows are derived from ``UrgencyScorer/terms(for:now:)``, which itself
// iterates ``UrgencyScorer/termProviders`` — this file hardcodes no term
// list, so a term added there (tag/blocking coefficients, still landing in a
// parallel worktree as of this ticket) appears here automatically.
//
// Hosted as a computed projection on ``ActionFieldsModel`` (see
// `ledger(for:)` in ActionFields.swift) rather than a standalone
// `@Observable` model: the ledger carries no session state of its own — no
// draft, nothing to reset between selections — it is a pure function of
// already-fetched records, the selected action, and `now`, so a second
// `@Observable` lifecycle to keep in sync with the panel's selection would
// buy nothing. The one real cost of that choice, mixing scoring plumbing
// into a field-editing model, is contained here: ``UrgencyLedger`` itself
// knows nothing about `ActionFieldsModel`, `@FetchAll`, or SwiftUI, and is
// unit-tested independently of both (LedgerTests.swift).

import DesignSystem
import Foundation
import SwiftUI
import UrgencyEngine

// MARK: - Model

/// One line of the ledger: a term's display identity, its human-readable
/// trace, and its signed contribution to the total. A thin wrapper over
/// ``UrgencyEngine/UrgencyTerm`` — this type exists to give the view a
/// display-ready `id`/`label` pairing and the "show it even at zero, but
/// dimmed" rule (PRD §8.3/§10), not to recompute anything the engine already
/// derived.
public struct LedgerRow: Sendable, Equatable, Identifiable {
  /// The underlying engine term, in full — exposed so a test (or a future
  /// caller) that already has a hand-built ``UrgencyEngine/UrgencyTerm`` can
  /// compare against a row directly rather than through this type's
  /// re-exposed fields.
  public var term: UrgencyTerm

  public init(term: UrgencyTerm) { self.term = term }

  /// Stable per-row identity. ``UrgencyEngine/UrgencyTerm/name`` is unique
  /// per term type by construction — one entry per
  /// ``UrgencyScorer/termProviders`` element — so it doubles as an id with no
  /// separate counter needed.
  public var id: String { term.name }

  /// Display label. Deliberately generic (`.capitalized` over the engine's
  /// stable identifier) rather than a per-term switch: a hardcoded
  /// name→label map would need editing every time a term lands — tag and
  /// blocking are landing in a parallel worktree as of this ticket — and
  /// would silently stop being exhaustive the moment someone forgot. If a
  /// raw identifier ever reads badly capitalized, that's copy feedback for
  /// design review, not a reason to hardcode a list here.
  public var label: String { term.name.capitalized }

  /// The trace text the engine already produces (e.g. `"due in 3 days"`,
  /// `"inherited from area Health (+3.0)"`) — the actual "show its work"
  /// content; this view renders it verbatim.
  public var detail: String { term.detail }

  public var contribution: Double { term.contribution }

  /// Whether this row should render as contributing nothing — dimmed, never
  /// hidden (PRD §8.3/§10's trust mechanism is "show ALL the work," including
  /// terms that currently have nothing to say). Deliberately keyed off the
  /// same one-decimal-rounded value the row's contribution text renders
  /// (``LedgerRowContent/contributionFormat`` rounds to the same precision),
  /// not the raw `contribution` double: a row whose true contribution is,
  /// say, 0.0375 displays "+0.0" either way, so it must dim like a genuinely
  /// -zero row too — otherwise the same visible text renders two different
  /// opacities depending on an invisible sub-decimal remainder, which is
  /// exactly the kind of thing this ledger exists to never do. Contributions
  /// under 0.05 in magnitude are therefore display-dimmed even though the
  /// un-rounded value is still summed into ``UrgencyLedger/total`` in full —
  /// this only governs what a row looks like, never the math.
  public var isZero: Bool { roundedContribution == 0 }

  /// `contribution`, rounded to the single decimal place actually shown in
  /// the UI. Private: this is an implementation detail of `isZero`, not a
  /// second public number callers should reach for instead of `contribution`.
  private var roundedContribution: Double { (contribution * 10).rounded() / 10 }
}

/// The full per-action urgency breakdown: every term (in scorer order) plus
/// the total that sums them — both derived from one scorer/context/now
/// triple, the same triple any other caller scoring the same action would
/// use.
public struct UrgencyLedger: Sendable, Equatable {
  public var rows: [LedgerRow]
  public var total: Double

  /// Builds the ledger from a scorer, a resolved context, and a clock
  /// reading. `total` is read from ``UrgencyScorer/score(for:now:)``
  /// directly — a second, independent summation of `rows` here would only
  /// ever be able to reproduce that number today, but would also be a
  /// second place that number could quietly stop matching if the scorer's
  /// definition of "total" ever grows a non-term adjustment; calling the
  /// scorer's own total method keeps this ledger's number and any other
  /// caller's number provably the same value, not just equal by coincidence
  /// of both reimplementing `Σ contribution`.
  public init(context: UrgencyContext, now: Date, scorer: UrgencyScorer) {
    self.rows = scorer.terms(for: context, now: now).map(LedgerRow.init)
    self.total = scorer.score(for: context, now: now)
  }
}

// MARK: - View

/// The read-only ledger section's content: every ``LedgerRow`` in scorer
/// order, then a ruled-off total. Thin by design — all the row/label/dimming
/// decisions live on ``LedgerRow``/``UrgencyLedger`` above so this view only
/// arranges and styles already-decided values.
public struct UrgencyLedgerView: View {
  let ledger: UrgencyLedger

  public init(ledger: UrgencyLedger) { self.ledger = ledger }

  public var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.space2) {
      ForEach(ledger.rows) { row in LedgerRowContent(row: row) }

      Rectangle().fill(DesignTokens.Color.ledgerRule).frame(height: 1)

      HStack {
        Text("Total").font(
          DesignTokens.Typography.sans(DesignTokens.Typography.textSm, weight: .medium)
        )
        Spacer()
        // The exact same component (score + format + heat bucketing) the
        // engage row renders (``ListFeature``'s `ActionRow`) — reusing it
        // rather than a second `Text(total, format:)` is what makes "matches
        // the displayed total exactly" a structural guarantee, not a
        // separately-maintained coincidence.
        UrgencyScore(provisionalScore: ledger.total)
      }
    }
  }
}

/// One ledger row: name + trace on the left, the signed contribution
/// (monospaced numerals, per the handoff's "mono for every number... the
/// urgency ledger" rule) on the right. Zero-contribution rows render at
/// reduced opacity rather than being filtered out — see ``LedgerRow/isZero``.
private struct LedgerRowContent: View {
  let row: LedgerRow

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.space2) {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.spacePx) {
        Text(row.label).font(
          DesignTokens.Typography.sans(DesignTokens.Typography.textSm, weight: .medium)
        ).foregroundStyle(DesignTokens.Color.textPrimary)
        Text(row.detail).font(DesignTokens.Typography.sans(DesignTokens.Typography.textXs))
          .foregroundStyle(DesignTokens.Color.textSecondary)
      }
      Spacer(minLength: DesignTokens.Spacing.space2)
      Text(row.contribution, format: Self.contributionFormat).font(
        DesignTokens.Typography.mono(DesignTokens.Typography.textXs, weight: .medium)
      ).monospacedDigit().foregroundStyle(contributionColor)
    }.opacity(row.isZero ? 0.5 : 1).accessibilityElement(children: .combine)
  }

  /// `ledgerAdd` for a term building urgency, `ledgerReduce` for one easing
  /// it off, `textFaint` for a currently-inert term — the running total
  /// alone carries a heat color (``DesignSystem/UrgencyHeat``); these traces
  /// deliberately stay neutral so nothing competes with it (see
  /// ``DesignTokens/Color/ledgerAdd``'s doc comment).
  private var contributionColor: SwiftUI.Color {
    if row.isZero { return DesignTokens.Color.textFaint }
    return row.contribution > 0 ? DesignTokens.Color.ledgerAdd : DesignTokens.Color.ledgerReduce
  }

  /// Same one-decimal, non-grouping, `en_US_POSIX`-pinned shape as
  /// ``DesignSystem/UrgencyScore/scoreFormat``, plus an explicit sign
  /// (`always(includingZero:)`) so a zero-contribution row still reads
  /// "+0.0" rather than a bare, ambiguous "0.0" — every other row in the
  /// ledger carries a sign, and the trust mechanism is signed contributions,
  /// not just magnitudes.
  fileprivate static let contributionFormat = FloatingPointFormatStyle<Double>.number.precision(
    .fractionLength(1)
  ).sign(strategy: .always(includingZero: true)).grouping(.never).locale(
    Locale(identifier: "en_US_POSIX")
  )
}

#Preview("UrgencyLedgerView") {
  let terms: [UrgencyTerm] = [
    UrgencyTerm(name: "priority", coefficient: 6, magnitude: 1, detail: "priority: high"),
    UrgencyTerm(name: "age", coefficient: 0.1, magnitude: 4, detail: "available 4 days ago"),
    UrgencyTerm(name: "due", coefficient: 0.5, magnitude: 11, detail: "due in 3 days"),
    UrgencyTerm(name: "planned", coefficient: 1, magnitude: 0, detail: "no planned date"),
    UrgencyTerm(name: "triage", coefficient: 8, magnitude: 0, detail: "not in Triage"),
    UrgencyTerm(
      name: "inheritance",
      coefficient: 3,
      magnitude: 1,
      detail: "inherited from area Health (+3.0)"
    ),
  ]
  UrgencyLedgerView(
    ledger: UrgencyLedger(
      rows: terms.map(LedgerRow.init),
      total: terms.reduce(0) { $0 + $1.contribution }
    )
  ).padding().frame(width: 320)
}

extension UrgencyLedger {
  /// Preview/test-only convenience constructor for pre-computed rows/total,
  /// bypassing the scorer call in ``init(context:now:scorer:)`` — used only
  /// where the caller already has both values in hand (this file's preview).
  fileprivate init(rows: [LedgerRow], total: Double) {
    self.rows = rows
    self.total = total
  }
}
