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
}
