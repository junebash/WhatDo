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

  /// A ``SharedModels/Tag`` — a user-defined label, the GTD "context" (PRD
  /// §8.2). Carries its own create/setFields/delete lifecycle like
  /// action/project/area; ``tagMembership`` is the separate link-row kind
  /// that attaches a tag to an action (DO-53).
  case tag

  /// A ``SharedModels/TagMembership`` — one "action carries tag" link row
  /// (DO-53). Create/delete only (no `setFields`): a membership either
  /// exists or doesn't, so there is nothing to edit in place. See the type's
  /// doc comment for why this is never an array field on either side.
  case tagMembership

  /// A ``SharedModels/EnergyOption`` — one entry in the user-configurable,
  /// reorderable energy option set (DO-52), e.g. the default High/Medium/Low.
  case energyOption

  /// A ``SharedModels/BlocksLink`` — a typed "blocks" relationship between a
  /// project or action and another project or action (DO-51). Create/delete
  /// only, like ``tagMembership``; endpoints are type-restricted to
  /// {project, action} by ``SharedModels/BlocksEndpoint``.
  case blocksLink

  /// A ``SharedModels/RelatesToLink`` — a typed "relates to" relationship
  /// spanning any two of {area, project, action} (DO-51). Create/delete
  /// only, like ``tagMembership``.
  case relatesToLink

  /// A ``ViewSpec/Preset`` — a named, saveable ``ViewSpec/ViewSpec`` surfaced
  /// as a one-tap engage button (PRD §8.6; DO-35). Carries the same
  /// create/setFields/delete lifecycle as ``tag``/``energyOption``; the
  /// wrapped ``ViewSpec/ViewSpec`` itself is opaque to this layer — every
  /// fold stores and replays it as one JSON-encoded value, never inspecting
  /// its contents. The seeded Today preset (``ViewSpec/Preset/today``) has a
  /// well-known id, like ``coefficientConfig``'s — but, unlike that
  /// singleton, is an ordinary row with a normal create/delete lifecycle:
  /// nothing here refuses a delete of it. "Non-deletable" (DO-99 §3.5) is a
  /// UI-layer policy this sweep deliberately leaves unenforced at the
  /// mutation layer — see the DO-35 worker's final report for why.
  case preset
}
