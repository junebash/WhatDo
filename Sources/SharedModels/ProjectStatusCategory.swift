/// The lifecycle **category** of a ``Project`` (PRD §8.4).
///
/// Like ``ActionStatusCategory``, this is the fixed set of *categories* the
/// urgency/visibility engine reasons about; the user-editable *named statuses*
/// layered on top are deferred to v1.5. Persisting the category value (rather
/// than a free-form label) keeps that named-status layer a non-breaking
/// addition later — a status becomes a row with a category foreign-key, no
/// migration of existing data.
///
/// Projects have no Triage state: they are created deliberately, not captured,
/// so the parentless-inbox category actions need does not exist here. Instead
/// projects distinguish *active* from *on hold*, which gates whether their
/// actions surface in the engage list (PRD §8.4).
///
/// The raw values are stable wire/storage strings; do not renumber or rename
/// them, since they are persisted and synced.
public enum ProjectStatusCategory: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  /// Being actively worked; the project's actions are eligible for engage.
  case active

  /// Paused — someday/maybe or blocked at the project level. Its actions are
  /// hidden from engage until the project is reactivated. New projects start
  /// here (PRD §8.4).
  case onHold

  /// Terminal: completed.
  case done

  /// Terminal: abandoned.
  case cancelled

  /// Whether the project has left the active lifecycle (`Done` or
  /// `Cancelled`) — mirrors ``SharedModels/ActionStatusCategory/isTerminal``.
  /// Consulted by ``SharedMutations/MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``
  /// (PRD §8.4 "terminal requires descendants resolved first," DO-39) to
  /// decide whether a `projectStatus` write is *entering* a terminal state at
  /// all, and by ``SharedMutations/ContainmentDescendant`` to decide whether a
  /// project blocks an ancestor's own terminal transition.
  public var isTerminal: Bool {
    switch self {
    case .active, .onHold: false
    case .done, .cancelled: true
    }
  }

  /// The statuses a single explicit status-change gesture may offer from this
  /// one (DO-40) — mirrors ``SharedModels/ActionStatusCategory/nextStatuses``;
  /// see that doc for why this is gesture-surface guidance, not a
  /// `MutationValidation`-enforced invariant, and for the open question (June)
  /// of whether a terminal project should ever be reopenable.
  public var nextStatuses: Set<ProjectStatusCategory> {
    switch self {
    case .active: [.onHold, .done, .cancelled]
    case .onHold: [.active, .done, .cancelled]
    case .done, .cancelled: []
    }
  }
}
