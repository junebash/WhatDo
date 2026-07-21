/// The lifecycle **category** of an ``Area`` (PRD §8.4).
///
/// Like ``ActionStatusCategory`` and ``ProjectStatusCategory``, this is the
/// fixed set of *categories* the urgency/visibility engine reasons about; the
/// user-editable *named statuses* layered on top are deferred to v1.5.
/// Persisting the category value (rather than a free-form label) keeps that
/// named-status layer a non-breaking addition later — a status becomes a row
/// with a category foreign-key, no migration of existing data.
///
/// Areas are ongoing spheres of responsibility, not finite outcomes: unlike
/// actions and projects they never "complete." The terminal state is
/// ``retired`` — the area is no longer maintained — rather than a done state.
///
/// The raw values are stable wire/storage strings; do not renumber or rename
/// them, since they are persisted and synced.
public enum AreaStatusCategory: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  /// Being actively maintained; the area's projects and actions are eligible
  /// for engage. New areas start here (PRD §8.4).
  case active

  /// Paused — the area is not currently being tended. Its projects and
  /// actions are hidden from engage until the area is reactivated.
  case onHold

  /// Terminal: the area is no longer maintained.
  case retired

  /// Whether the area has left the active lifecycle — mirrors
  /// ``SharedModels/ActionStatusCategory/isTerminal``/``SharedModels/ProjectStatusCategory/isTerminal``.
  /// An area has only one terminal category (`retired`; areas never
  /// "complete"), unlike Action/Project's Done/Cancelled pair. Consulted by
  /// ``SharedMutations/MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``
  /// (PRD §8.4, DO-39) and ``SharedMutations/ContainmentDescendant``.
  public var isTerminal: Bool {
    switch self {
    case .active, .onHold: false
    case .retired: true
    }
  }

  /// The statuses a single explicit status-change gesture may offer from this
  /// one (DO-40) — mirrors ``SharedModels/ActionStatusCategory/nextStatuses``;
  /// see that doc for why this is gesture-surface guidance, not a
  /// `MutationValidation`-enforced invariant.
  public var nextStatuses: Set<AreaStatusCategory> {
    switch self {
    case .active: [.onHold, .retired]
    case .onHold: [.active, .retired]
    case .retired: []
    }
  }
}
