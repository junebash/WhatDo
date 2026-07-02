/// Which kind of entity a ``Mutation`` targets.
///
/// The envelope carries the target's kind alongside its raw UUID so the server
/// (and the replay engine) can route a mutation without decoding its whole
/// operation first. The raw values are stable wire/storage strings; do not
/// rename them, since they are persisted and synced.
///
/// The slice touches two kinds: the ``SharedModels/Action`` itself and the
/// single per-user coefficient configuration whose per-priority multipliers feed
/// the urgency sort (PRD §8.2/§8.11). More kinds (projects, areas, tags, links)
/// land as those entities do; adding a case is a non-breaking extension.
public enum EntityKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
  /// An ``SharedModels/Action`` — the executable unit of work the engage list
  /// ranks (PRD §8.1).
  case action

  /// The single, per-user coefficient configuration: a map from priority level
  /// to the urgency multiplier the user set (PRD §8.2). One logical row in the
  /// single-user v0.5 world, addressed by ``CoefficientConfig/entityID``.
  case coefficientConfig

  /// A ``SharedModels/Project`` — a multi-step outcome that groups actions
  /// toward a goal (PRD §8.1).
  case project

  /// An ``SharedModels/Area`` — an ongoing sphere of responsibility that
  /// projects and actions are filed under (PRD §8.1).
  case area
}
