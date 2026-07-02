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
}
