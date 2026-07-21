/// The lifecycle **category** of an ``Action`` (PRD §8.4).
///
/// WhatDo follows a Linear-style split between the fixed set of *categories*
/// the urgency/visibility engine reasons about and the user-editable *named
/// statuses* layered on top. That named-status layer is deferred to v1.5; in
/// v0.5 one status is exactly one category. Persisting the status as a category
/// value (rather than a free-form label) keeps the named-status layer a
/// non-breaking addition later — a status becomes a row with a category
/// foreign-key, no migration of existing data.
///
/// The raw values are stable wire/storage strings; do not renumber or rename
/// them, since they are persisted and synced.
public enum ActionStatusCategory: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  /// The inbox state: captured but not yet clarified. The only category in
  /// which an action may be parentless (PRD §8.4).
  case triage

  /// Clarified and filed, but not yet actionable in the current horizon.
  case backlog

  /// Actionable now; eligible to appear in the engage list.
  case toDo

  /// Terminal: completed.
  case done

  /// Terminal: abandoned.
  case cancelled

  /// Whether the action has left the active lifecycle (`Done` or `Cancelled`).
  /// Terminal actions drop out of engage (§8.4) and — per FU-01 — are exempt
  /// from the parent-required rule: a completed or cancelled action needs no
  /// container, so a bare Triage capture can be checked off directly.
  public var isTerminal: Bool {
    switch self {
    case .triage, .backlog, .toDo: false
    case .done, .cancelled: true
    }
  }

  /// The statuses a single explicit status-change gesture may offer from this
  /// one (DO-40) — the per-type workflow PRD §8.4 describes as "Triage ↔
  /// Backlog ↔ To Do → Done/Cancelled": the three active categories are
  /// mutually reachable (clarifying a Triage capture may graduate it straight
  /// to To Do, not only via Backlog — PRD §8.7 "clarify = assign a parent"
  /// names both as direct destinations), and any of the three may complete or
  /// cancel directly. Empty for `done`/`cancelled`: this is a *gesture-surface*
  /// model (what a one-tap UI control should offer), not a hard invariant —
  /// ``SharedMutations/MutationValidation`` does not reject a manual reopen via
  /// `setFields`, since PRD §8.10's enumerated server-reject invariants don't
  /// name transition-legality at all (unlike ``SharedMutations/MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``,
  /// which *is* PRD-mandated, §8.4 "terminal requires descendants resolved
  /// first"). Whether a terminal action should ever be reopenable through the
  /// full field editor is an open product question — flagged for June, not
  /// decided here.
  public var nextStatuses: Set<ActionStatusCategory> {
    switch self {
    case .triage: [.backlog, .toDo, .done, .cancelled]
    case .backlog: [.triage, .toDo, .done, .cancelled]
    case .toDo: [.triage, .backlog, .done, .cancelled]
    case .done, .cancelled: []
    }
  }
}
