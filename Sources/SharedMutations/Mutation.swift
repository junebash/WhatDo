import Foundation
import SharedModels
import SharedUtilities
import Tagged
import ViewSpec

/// The kind of change a ``Mutation`` carries — an append-only, replayable op.
///
/// The slice's three op kinds (PRD §8.11): create an entity, set one or more
/// fields, or delete (tombstone). A `create*` op carries the full initial
/// entity snapshot so replay can insert it in one step; later `setFields`
/// writes override individual fields by last-writer-wins. The P5 domain
/// expansion adds a fourth family (PRD §8.4, JB-278): the payload-less
/// kind-conversion ops `convertToProject`/`convertToAction`, which change an
/// entity's kind in place at the same id.
///
/// ## Create-op shape: one typed case per entity kind
///
/// Create is modeled as a **per-entity case** (`createAction(Action)`, and
/// later `createProject`/`createArea`) rather than a single generic
/// `create(EntityKind, someUntypedPayload)`. The snapshot then stays fully
/// typed end-to-end — a `createAction` can only carry an ``SharedModels/Action``
/// — so no fold ever decodes a payload into `Any` or force-casts, matching the
/// PointFree house style used across the domain layer. `setFields` and `delete`
/// are already entity-agnostic (they route on ``FieldChange`` case and
/// ``Mutation/entityKind`` respectively), so only create needs a per-kind arm.
///
/// ## Adding a new entity kind (the mechanical recipe)
///
/// Threading a second concrete entity (e.g. `Project`) through
/// create → mutate → materialize touches only these localized spots, and the
/// compiler flags every one that a new case makes non-exhaustive — none of the
/// existing `Action` logic is rewritten:
/// 1. Add the entity value type in `SharedModels` and its ``EntityKind`` case.
/// 2. Add a `createProject(Project)` case here, plus its ``FieldChange`` cases.
/// 3. Add `Mutation` factory methods (`create`, `set…Fields`, `delete…`).
/// 4. In each of the three folds — ``WorldState/apply(_:)``, the client's
///    `DatabaseClient.materialize`, and the server's
///    `PostgresMutationStore.materialize` — add: the `create` arm, a `delete`
///    arm in the per-kind `applyDelete`, and a per-field arm that delegates to a
///    new `apply…Field` sibling. Each fold already isolates its per-entity work
///    behind these seams, so this is copy-and-adapt, not a structural change.
/// 5. Extend ``MutationValidation`` and `Mutation.targetTitle`.
public enum Operation: Codable, Sendable, Equatable {
  /// Create an action with its initial snapshot. Only valid for
  /// ``EntityKind/action``.
  case createAction(Action)

  /// Create a project with its initial snapshot. Only valid for
  /// ``EntityKind/project``.
  case createProject(Project)

  /// Create an area with its initial snapshot. Only valid for
  /// ``EntityKind/area``.
  case createArea(Area)

  /// Create a tag with its initial snapshot. Only valid for
  /// ``EntityKind/tag`` (DO-53).
  case createTag(Tag)

  /// Create an action↔tag membership link row with its initial snapshot. Only
  /// valid for ``EntityKind/tagMembership`` (DO-53). Has no corresponding
  /// `setFields`/field-change cases — a membership either exists or doesn't;
  /// see ``SharedModels/TagMembership``'s doc comment for the convergent
  /// tag/untag discipline every caller must follow.
  case createTagMembership(TagMembership)

  /// Create an energy option with its initial snapshot. Only valid for
  /// ``EntityKind/energyOption`` (DO-52).
  case createEnergyOption(EnergyOption)

  /// Create a blocks link with its initial snapshot. Only valid for
  /// ``EntityKind/blocksLink`` (DO-51). No corresponding `setFields` — see
  /// ``SharedModels/BlocksLink``.
  case createBlocksLink(BlocksLink)

  /// Create a relates-to link with its initial snapshot. Only valid for
  /// ``EntityKind/relatesToLink`` (DO-51). No corresponding `setFields` — see
  /// ``SharedModels/RelatesToLink``.
  case createRelatesToLink(RelatesToLink)

  /// Create a preset with its initial snapshot. Only valid for
  /// ``EntityKind/preset`` (DO-35).
  case createPreset(Preset)

  /// Write one or more fields (per-field LWW). The entity is created implicitly
  /// on first write for kinds without a `create` op (e.g. the coefficient
  /// config).
  case setFields([FieldChange])

  /// Tombstone the entity. Terminal: a tombstoned entity ignores all later
  /// writes and cannot be recreated (PRD §8.10, soft-delete via tombstones).
  case delete

  /// Convert the target action into a project **at the same id** (PRD §8.4):
  /// clarify decided a captured action is really a multi-step outcome, so the
  /// entity changes kind in place, keeping its UUID so relationship links and
  /// sync history survive. Carries no payload — every fold derives the
  /// converted snapshot from the entity's *current* state through the shared
  /// mapping on ``SharedModels/Project/init(converting:)``. Only valid for
  /// ``EntityKind/action`` (the envelope names the *source* kind, the entity
  /// the mutation targets).
  case convertToProject

  /// Convert the target project into an action at the same id — the reverse of
  /// ``convertToProject``, for a project that turns out to be a single step.
  /// Field mapping: ``SharedModels/Action/init(converting:)``. Only valid for
  /// ``EntityKind/project``.
  case convertToAction
}

/// One entry in the append-only mutation log — the unit of sync (PRD §8.10).
///
/// A mutation is minted **offline** against a client-generated entity UUID,
/// stamped with the author device and a client wall-clock `timestamp`, and left
/// with a `nil` ``sequence`` until the server totally-orders it. It is a pure
/// value type — `Codable` for the wire, `Sendable` for concurrent sync — so the
/// identical shape crosses the boundary and replays on either side.
///
/// See the module doc for the per-field last-writer-wins ordering these
/// envelopes participate in.
public struct Mutation: Codable, Sendable, Equatable, Identifiable {
  /// Stable, client-generated identifier for this log entry, assigned offline.
  /// Distinct from the *entity* it targets (``entityID``): one entity accretes
  /// many mutations, each with its own id. Also the idempotency key — the server
  /// can dedupe a re-sent mutation by id.
  public var id: SharedUtilities.EntityID<Mutation>

  /// The raw UUID of the entity this mutation targets, scoped by ``entityKind``.
  /// Stored untyped because the log is heterogeneous; helpers reconstruct the
  /// phantom-typed id (e.g. `EntityID<Action>`) when materializing.
  public var entityID: UUID

  /// Which kind of entity ``entityID`` names.
  public var entityKind: EntityKind

  /// The author — the device/user that minted the mutation. Always
  /// ``DeviceID/local`` in the single-user v0.5 (PRD §8.10).
  public var author: DeviceID

  /// The client wall-clock instant the mutation was created. Every field the
  /// mutation writes is stamped with this instant; it is the field-timestamp
  /// tiebreak in last-writer-wins.
  public var timestamp: Date

  /// The change itself.
  public var operation: Operation

  /// The server-assigned position in the total order, or `nil` until the server
  /// has ordered this mutation. Unique and monotonically increasing across the
  /// log; the primary key for last-writer-wins and for the ``PullCursor``.
  public var sequence: Int?

  public init(
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    entityID: UUID,
    entityKind: EntityKind,
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    operation: Operation,
    sequence: Int? = nil
  ) {
    self.id = id
    self.entityID = entityID
    self.entityKind = entityKind
    self.author = author
    self.timestamp = timestamp
    self.operation = operation
    self.sequence = sequence
  }
}

extension Mutation {
  /// The human-readable title this mutation sets on its target, when it carries
  /// one: the snapshot title of a `createAction`, or a `setFields` title write.
  /// `nil` for ops that don't name a title (a bare `delete`, a non-title field
  /// write, a coefficient change) — callers fall back to the entity id.
  ///
  /// Used to name the affected item in a user-facing rollback message: the
  /// reject path carries only mutation ids, so the client reads the title back
  /// off the pushed mutation it must undo.
  public var targetTitle: String? {
    switch operation {
    case .createAction(let action): return action.title
    case .createProject(let project): return project.title
    case .createArea(let area): return area.title
    case .createTag(let tag): return tag.name
    case .createTagMembership: return nil
    case .createEnergyOption(let option): return option.name
    case .createBlocksLink, .createRelatesToLink: return nil
    case .createPreset(let preset): return preset.name
    case .setFields(let changes):
      for change in changes {
        switch change {
        case .title(let title), .projectTitle(let title), .areaTitle(let title),
          .tagName(let title), .energyOptionName(let title), .presetName(let title):
          return title
        default: continue
        }
      }
      return nil
    case .delete, .convertToProject, .convertToAction: return nil
    }
  }
}

extension Mutation {
  /// Mint a create-action mutation. `entityID`/`entityKind` are derived from the
  /// snapshot so the envelope and payload can't disagree.
  public static func create(
    _ action: Action,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: action.id.rawValue,
      entityKind: .action,
      author: author,
      timestamp: timestamp,
      operation: .createAction(action),
      sequence: sequence
    )
  }

  /// Mint a set-fields mutation targeting an action.
  public static func setActionFields(
    _ actionID: SharedUtilities.EntityID<Action>,
    _ changes: [FieldChange],
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: actionID.rawValue,
      entityKind: .action,
      author: author,
      timestamp: timestamp,
      operation: .setFields(changes),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting an action.
  public static func deleteAction(
    _ actionID: SharedUtilities.EntityID<Action>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: actionID.rawValue,
      entityKind: .action,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a create-project mutation. `entityID`/`entityKind` are derived from
  /// the snapshot so the envelope and payload can't disagree.
  public static func create(
    _ project: Project,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: project.id.rawValue,
      entityKind: .project,
      author: author,
      timestamp: timestamp,
      operation: .createProject(project),
      sequence: sequence
    )
  }

  /// Mint a set-fields mutation targeting a project.
  public static func setProjectFields(
    _ projectID: SharedUtilities.EntityID<Project>,
    _ changes: [FieldChange],
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: projectID.rawValue,
      entityKind: .project,
      author: author,
      timestamp: timestamp,
      operation: .setFields(changes),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting a project.
  public static func deleteProject(
    _ projectID: SharedUtilities.EntityID<Project>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: projectID.rawValue,
      entityKind: .project,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a create-area mutation. `entityID`/`entityKind` are derived from the
  /// snapshot so the envelope and payload can't disagree.
  public static func create(
    _ area: Area,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: area.id.rawValue,
      entityKind: .area,
      author: author,
      timestamp: timestamp,
      operation: .createArea(area),
      sequence: sequence
    )
  }

  /// Mint a set-fields mutation targeting an area.
  public static func setAreaFields(
    _ areaID: SharedUtilities.EntityID<Area>,
    _ changes: [FieldChange],
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: areaID.rawValue,
      entityKind: .area,
      author: author,
      timestamp: timestamp,
      operation: .setFields(changes),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting an area.
  public static func deleteArea(
    _ areaID: SharedUtilities.EntityID<Area>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: areaID.rawValue,
      entityKind: .area,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a convert-to-project mutation targeting an action (§8.4): the target
  /// keeps its UUID and re-materializes as a project. The envelope names the
  /// *source* kind, `.action` — the entity as it currently exists.
  public static func convertToProject(
    _ actionID: SharedUtilities.EntityID<Action>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: actionID.rawValue,
      entityKind: .action,
      author: author,
      timestamp: timestamp,
      operation: .convertToProject,
      sequence: sequence
    )
  }

  /// Mint a convert-to-action mutation targeting a project (§8.4): the target
  /// keeps its UUID and re-materializes as an action. The envelope names the
  /// *source* kind, `.project` — the entity as it currently exists.
  public static func convertToAction(
    _ projectID: SharedUtilities.EntityID<Project>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: projectID.rawValue,
      entityKind: .project,
      author: author,
      timestamp: timestamp,
      operation: .convertToAction,
      sequence: sequence
    )
  }

  /// Mint a create-tag mutation. `entityID`/`entityKind` are derived from the
  /// snapshot so the envelope and payload can't disagree.
  public static func create(
    _ tag: Tag,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: tag.id.rawValue,
      entityKind: .tag,
      author: author,
      timestamp: timestamp,
      operation: .createTag(tag),
      sequence: sequence
    )
  }

  /// Mint a set-fields mutation targeting a tag.
  public static func setTagFields(
    _ tagID: SharedUtilities.EntityID<Tag>,
    _ changes: [FieldChange],
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: tagID.rawValue,
      entityKind: .tag,
      author: author,
      timestamp: timestamp,
      operation: .setFields(changes),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting a tag.
  public static func deleteTag(
    _ tagID: SharedUtilities.EntityID<Tag>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: tagID.rawValue,
      entityKind: .tag,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a create-tag-membership mutation — the "tag" half of tag/untag
  /// (DO-53). `entityID`/`entityKind` are derived from the snapshot; the
  /// membership row's own freshly-generated `id` (not `actionID`/`tagID`) is
  /// what this mutation targets. See ``SharedModels/TagMembership`` for why a
  /// caller should mint this only when its local projection shows no live row
  /// for this `(actionID, tagID)` pair already.
  public static func create(
    _ membership: TagMembership,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: membership.id.rawValue,
      entityKind: .tagMembership,
      author: author,
      timestamp: timestamp,
      operation: .createTagMembership(membership),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting one tag-membership row — the
  /// "untag" half. Per ``SharedModels/TagMembership``'s convergent-untag
  /// discipline, a caller removing a tag from an action must call this once
  /// per **every** live membership row it currently knows for that
  /// `(actionID, tagID)` pair, not just one — see the type's doc comment.
  public static func deleteTagMembership(
    _ membershipID: SharedUtilities.EntityID<TagMembership>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: membershipID.rawValue,
      entityKind: .tagMembership,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a create-energy-option mutation. `entityID`/`entityKind` are derived
  /// from the snapshot so the envelope and payload can't disagree.
  public static func create(
    _ option: EnergyOption,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: option.id.rawValue,
      entityKind: .energyOption,
      author: author,
      timestamp: timestamp,
      operation: .createEnergyOption(option),
      sequence: sequence
    )
  }

  /// Mint a set-fields mutation targeting an energy option (name and/or
  /// display-order index).
  public static func setEnergyOptionFields(
    _ optionID: SharedUtilities.EntityID<EnergyOption>,
    _ changes: [FieldChange],
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: optionID.rawValue,
      entityKind: .energyOption,
      author: author,
      timestamp: timestamp,
      operation: .setFields(changes),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting an energy option.
  public static func deleteEnergyOption(
    _ optionID: SharedUtilities.EntityID<EnergyOption>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: optionID.rawValue,
      entityKind: .energyOption,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a create-blocks-link mutation. `entityID`/`entityKind` are derived
  /// from the snapshot so the envelope and payload can't disagree.
  public static func create(
    _ link: BlocksLink,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: link.id.rawValue,
      entityKind: .blocksLink,
      author: author,
      timestamp: timestamp,
      operation: .createBlocksLink(link),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting a blocks link.
  public static func deleteBlocksLink(
    _ linkID: SharedUtilities.EntityID<BlocksLink>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: linkID.rawValue,
      entityKind: .blocksLink,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a create-relates-to-link mutation. `entityID`/`entityKind` are
  /// derived from the snapshot so the envelope and payload can't disagree.
  public static func create(
    _ link: RelatesToLink,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: link.id.rawValue,
      entityKind: .relatesToLink,
      author: author,
      timestamp: timestamp,
      operation: .createRelatesToLink(link),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting a relates-to link.
  public static func deleteRelatesToLink(
    _ linkID: SharedUtilities.EntityID<RelatesToLink>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: linkID.rawValue,
      entityKind: .relatesToLink,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }

  /// Mint a set-coefficient mutation targeting the single coefficient-config
  /// entity (``CoefficientConfig/entityID``).
  public static func setCoefficient(
    _ priority: Priority,
    to value: Double,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: CoefficientConfig.entityID,
      entityKind: .coefficientConfig,
      author: author,
      timestamp: timestamp,
      operation: .setFields([.coefficient(priority, value)]),
      sequence: sequence
    )
  }

  /// Mint a set-fields mutation targeting the coefficient-config entity with
  /// any of the DO-43 term knobs (``FieldChange/dueCoefficient(_:)``,
  /// ``FieldChange/plannedCoefficient(_:)``, etc.) — the general batch
  /// entrypoint for that entity, mirroring ``setTagFields(_:_:id:author:timestamp:sequence:)``
  /// and ``setEnergyOptionFields(_:_:id:author:timestamp:sequence:)``.
  /// ``setCoefficient(_:to:id:author:timestamp:sequence:)`` remains the
  /// dedicated convenience for the one field (priority) that carries a
  /// per-key argument beyond a bare value.
  public static func setCoefficientConfigFields(
    _ changes: [FieldChange],
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: CoefficientConfig.entityID,
      entityKind: .coefficientConfig,
      author: author,
      timestamp: timestamp,
      operation: .setFields(changes),
      sequence: sequence
    )
  }

  // MARK: - Presets (DO-35)

  /// Mint a create-preset mutation. `entityID`/`entityKind` are derived from
  /// the snapshot so the envelope and payload can't disagree.
  ///
  /// Seeding the built-in Today preset (``ViewSpec/Preset/today``, at its
  /// well-known ``ViewSpec/Preset/todayID``) is this same call with that
  /// value — "insert if no live row already exists at that id," exactly the
  /// pattern ``ViewSpec/Preset/today``'s own doc comment describes. This
  /// sweep does not build the *general* seed-on-first-run mechanism
  /// (DO-110/114 own that); a caller wanting Today seeded today must mint
  /// this mutation itself, guarded by its own "have I already seeded?"
  /// check.
  public static func create(
    _ preset: Preset,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: preset.id.rawValue,
      entityKind: .preset,
      author: author,
      timestamp: timestamp,
      operation: .createPreset(preset),
      sequence: sequence
    )
  }

  /// Mint a set-fields mutation targeting a preset (rename / re-point at a
  /// new ``ViewSpec/ViewSpec`` / reorder — DO-35's enumerated mutation set).
  /// There is no `setIsSeeded`: `isSeeded` is fixed at creation (see
  /// ``ViewSpec/Preset/isSeeded``'s doc), so it is never a `FieldChange`.
  public static func setPresetFields(
    _ presetID: SharedUtilities.EntityID<Preset>,
    _ changes: [FieldChange],
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: presetID.rawValue,
      entityKind: .preset,
      author: author,
      timestamp: timestamp,
      operation: .setFields(changes),
      sequence: sequence
    )
  }

  /// Mint a delete (tombstone) mutation targeting a preset. Nothing at this
  /// layer refuses this for a seeded preset (e.g. Today) — see
  /// ``EntityKind/preset``'s doc comment for why "non-deletable" is left as
  /// UI-layer policy rather than a mutation-validation rule.
  public static func deletePreset(
    _ presetID: SharedUtilities.EntityID<Preset>,
    id: SharedUtilities.EntityID<Mutation> = .generate(),
    author: DeviceID = .local,
    timestamp: Date = currentDate(),
    sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id,
      entityID: presetID.rawValue,
      entityKind: .preset,
      author: author,
      timestamp: timestamp,
      operation: .delete,
      sequence: sequence
    )
  }
}
