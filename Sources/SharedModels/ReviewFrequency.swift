import Foundation

/// How often a node asks to be reviewed (PRD §8.8) — a per-node cadence, not a
/// hard schedule. Marking a node reviewed advances its next-review date by this
/// frequency; a `nil` frequency (on ``SharedModels/Project/reviewFrequency``/
/// ``SharedModels/Area/reviewFrequency``) means "no recurring review," so
/// marking such a node reviewed simply clears its one-off ``reviewDate`` rather
/// than rescheduling it.
///
/// The cases are **calendar cadences, not fixed day counts**: "monthly" means
/// "the same day next month" (28–31 days depending on the month), not a flat 30
/// days — which is why ``nextDate(after:calendar:)`` advances through
/// `Calendar` rather than adding a raw `TimeInterval`. Ordered coarse-to-fine so
/// a picker built from ``allCases`` reads naturally.
///
/// A `String`-raw enum so it crosses the sync boundary as a stable wire token
/// (the ``SharedMutations`` field-change payload and both stores persist the raw
/// value) and gains a SQLite column representation for free on the client. Room
/// is deliberately left for a future `customDays(Int)` case (arbitrary intervals
/// are a v1.x nicety) without disturbing the shipped tokens.
public enum ReviewFrequency: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  case daily
  case weekly
  case biweekly
  case monthly
  case quarterly
  case yearly

  /// The calendar step this cadence advances by — the `(component, value)` pair
  /// fed to `Calendar.date(byAdding:)`. Kept private so callers reason in terms
  /// of ``nextDate(after:calendar:)`` (a whole future date) rather than
  /// re-deriving the arithmetic.
  private var step: (component: Calendar.Component, value: Int) {
    switch self {
    case .daily: return (.day, 1)
    case .weekly: return (.day, 7)
    case .biweekly: return (.day, 14)
    case .monthly: return (.month, 1)
    case .quarterly: return (.month, 3)
    case .yearly: return (.year, 1)
    }
  }

  /// The next review date after reviewing at `date`, advanced one cadence step.
  ///
  /// Advances from the passed-in moment — for "mark reviewed," that is *now*,
  /// not the previous (possibly long-overdue) `reviewDate`: reviewing a node a
  /// month late resets its cadence from the actual review, rather than
  /// preserving the stale schedule and immediately marking it due again (the
  /// GTD reading of §8.8's "advances its next-review date by the frequency").
  ///
  /// `Calendar.date(byAdding:)` is nominally failable (a nonexistent wall-clock
  /// result, e.g. a DST gap), so this defines that error out of existence with a
  /// day-count fallback rather than returning an optional a caller would have to
  /// unwrap: a review cadence must always yield a concrete next date.
  public func nextDate(after date: Date, calendar: Calendar = .current) -> Date {
    if let advanced = calendar.date(byAdding: step.component, value: step.value, to: date) {
      return advanced
    }
    return date.addingTimeInterval(fallbackDays * 86_400)
  }

  /// The approximate day count used only when calendar arithmetic can't produce
  /// a wall-clock date (see ``nextDate(after:calendar:)``). Never the primary
  /// path — months/years still advance by real calendar units in the common case.
  private var fallbackDays: TimeInterval {
    switch self {
    case .daily: return 1
    case .weekly: return 7
    case .biweekly: return 14
    case .monthly: return 30
    case .quarterly: return 91
    case .yearly: return 365
    }
  }

  /// A sentence-case label for pickers and captions ("Every week").
  public var displayName: String {
    switch self {
    case .daily: return "Every day"
    case .weekly: return "Every week"
    case .biweekly: return "Every 2 weeks"
    case .monthly: return "Every month"
    case .quarterly: return "Every 3 months"
    case .yearly: return "Every year"
    }
  }
}

/// The review facet shared by ``SharedModels/Project`` and
/// ``SharedModels/Area`` (PRD §8.8): the flat per-node checklist, the review
/// cadence, and the next-review date — plus the one predicate every review
/// surface (the needs-review list, the badge count, the session's due set) reads
/// to decide "is this node due."
///
/// Centralizing ``needsReview(now:)`` here keeps that decision in exactly one
/// place, so the badge, the list, and any store/test query can never drift on
/// what "due for review" means — and so review's "contributes no urgency"
/// promise stays structural: this predicate lives on the model, entirely
/// separate from ``UrgencyEngine`` scoring.
public protocol Reviewable {
  /// The flat list of prompted review questions (PRD §8.8), in author order.
  var reviewChecklist: [String] { get }

  /// The review cadence, or `nil` for a node with no recurring review.
  var reviewFrequency: ReviewFrequency? { get }

  /// When this node next asks to be reviewed, or `nil` if none is scheduled.
  var reviewDate: Date? { get }

  /// Whether this node's own lifecycle status is terminal (Done/Cancelled for a
  /// project, Retired for an area) — a terminal node is never surfaced for
  /// review, since there is nothing left to keep trustworthy.
  var isReviewStatusTerminal: Bool { get }
}

extension Reviewable {
  /// Whether this node is due for review at `now`: it has a scheduled
  /// ``reviewDate`` at or before `now` and is not terminal. The single source of
  /// truth for the needs-review filter and badge count (PRD §8.8).
  public func needsReview(now: Date) -> Bool {
    guard let reviewDate, !isReviewStatusTerminal else { return false }
    return reviewDate <= now
  }

  /// The ``reviewDate`` this node should carry after being marked reviewed at
  /// `now`: advanced one cadence step when a ``reviewFrequency`` is set,
  /// otherwise `nil` — a one-off review, once done, simply stops being due
  /// (PRD §8.8's "advances its next-review date by the frequency").
  public func nextReviewDate(reviewedAt now: Date, calendar: Calendar = .current) -> Date? {
    reviewFrequency?.nextDate(after: now, calendar: calendar)
  }
}
