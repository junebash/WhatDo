import Foundation
import SharedModels
import SharedUtilities
import Tagged
import ViewSpec

/// Addressing for the single per-user coefficient configuration.
///
/// v0.5 has exactly one coefficient config (one user, no auth), so it lives at a
/// fixed, well-known UUID rather than a generated one. Every
/// ``Mutation/setCoefficient(_:to:)`` targets this id.
public enum CoefficientConfig {
  /// The fixed entity id of the one coefficient-config row (`…C0EF`).
  public static let entityID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xC0, 0xEF))
}

/// A snapshot of every synced urgency coefficient knob (DO-43), raw and
/// default-free — `nil`/empty means "the user hasn't set this," never "use
/// zero." This is the whole coefficient-config entity assembled into one
/// value, so a caller (test, or the UrgencyEngine-wiring follow-up) reads one
/// clean thing instead of re-deriving it field-by-field from ``WorldState``
/// or the client's materialized tables.
///
/// Deliberately carries no defaults and no merge logic: resolving a `nil`
/// field against the engine's built-in default (``UrgencyEngine/DueDateTerm/defaultCoefficient``
/// and its siblings) is the consuming layer's job, exactly as
/// `ListModel.priorityCoefficients` already merges `priorityCoefficients`
/// with `PriorityTerm.defaultCoefficients` today — this module has no
/// `UrgencyEngine` dependency and must not gain one just to know a default
/// number.
public struct CoefficientConfigSnapshot: Sendable, Equatable {
  /// The user's per-priority urgency multipliers, as last written. Absence of
  /// a key means unset, mirroring ``WorldState/coefficients``.
  public var priorityCoefficients: [Priority: Double]

  /// The ``UrgencyEngine/DueDateTerm`` coefficient override.
  public var dueCoefficient: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` coefficient override.
  public var plannedCoefficient: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` base-boost override.
  public var plannedBaseBoost: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` per-day growth-rate override.
  public var plannedGrowthPerDay: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` cap override.
  public var plannedCap: Double?

  /// The ``UrgencyEngine/TriageModifierTerm`` coefficient override.
  public var triageModifierCoefficient: Double?

  /// The ``UrgencyEngine/BlockingTerm`` coefficient override.
  public var blockingMagnitudeCoefficient: Double?

  public init(
    priorityCoefficients: [Priority: Double] = [:],
    dueCoefficient: Double? = nil,
    plannedCoefficient: Double? = nil,
    plannedBaseBoost: Double? = nil,
    plannedGrowthPerDay: Double? = nil,
    plannedCap: Double? = nil,
    triageModifierCoefficient: Double? = nil,
    blockingMagnitudeCoefficient: Double? = nil
  ) {
    self.priorityCoefficients = priorityCoefficients
    self.dueCoefficient = dueCoefficient
    self.plannedCoefficient = plannedCoefficient
    self.plannedBaseBoost = plannedBaseBoost
    self.plannedGrowthPerDay = plannedGrowthPerDay
    self.plannedCap = plannedCap
    self.triageModifierCoefficient = triageModifierCoefficient
    self.blockingMagnitudeCoefficient = blockingMagnitudeCoefficient
  }
}

/// The materialized projection an ordered mutation log replays into — the pure,
/// in-memory "current state of the world" per the append-only log (PRD §8.10).
///
/// This is the reference materializer both sides can check against: the client's
/// SQLite store and the server's Postgres store are persistent projections of
/// the same fold, and this value type is the ground truth they must agree with.
/// It holds only what the slice needs — live actions, action tombstones, and the
/// coefficient table — and is deliberately free of urgency ranking (that is the
/// UrgencyEngine's job).
public struct WorldState: Sendable, Equatable {
  /// Live (non-tombstoned) actions, keyed by id.
  public var actions: [EntityID<Action>: Action]

  /// Ids of actions that have been tombstoned. Terminal: a tombstoned id never
  /// reappears in ``actions`` no matter what later writes arrive.
  public var tombstonedActions: Set<EntityID<Action>>

  /// The user's per-priority urgency multipliers, as last written.
  public var coefficients: [Priority: Double]

  // MARK: Coefficient-config term knobs (DO-43)
  //
  // Every field below lives on the same single, well-known-id coefficient-
  // config entity as `coefficients` — see ``CoefficientConfig``. Each is
  // `nil` until the user explicitly sets it, exactly like
  // ``SharedModels/Project/urgencyCoefficient``/``SharedModels/Area/urgencyCoefficient``:
  // this module stores only what the user overrode, never a resolved value,
  // so it has no reason to depend on `UrgencyEngine` (which owns every
  // term's built-in default). ``coefficientConfig`` below is the one
  // accessor that hands a caller the whole raw set at once.

  /// The ``UrgencyEngine/DueDateTerm`` coefficient override, or `nil` if unset.
  public var dueCoefficient: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` coefficient override, or `nil` if
  /// unset.
  public var plannedCoefficient: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` base-boost override, or `nil` if
  /// unset.
  public var plannedBaseBoost: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` per-day growth-rate override, or
  /// `nil` if unset.
  public var plannedGrowthPerDay: Double?

  /// The ``UrgencyEngine/PlannedDateTerm`` cap override, or `nil` if unset.
  public var plannedCap: Double?

  /// The ``UrgencyEngine/TriageModifierTerm`` coefficient override, or `nil`
  /// if unset.
  public var triageModifierCoefficient: Double?

  /// The ``UrgencyEngine/BlockingTerm`` coefficient override, or `nil` if
  /// unset — see ``FieldChange/blockingMagnitudeCoefficient(_:)``.
  public var blockingMagnitudeCoefficient: Double?

  /// Live (non-tombstoned) projects, keyed by id.
  public var projects: [EntityID<Project>: Project]

  /// Ids of projects that have been tombstoned. Terminal: a tombstoned id never
  /// reappears in ``projects`` no matter what later writes arrive.
  public var tombstonedProjects: Set<EntityID<Project>>

  /// Live (non-tombstoned) areas, keyed by id.
  public var areas: [EntityID<Area>: Area]

  /// Ids of areas that have been tombstoned. Terminal: a tombstoned id never
  /// reappears in ``areas`` no matter what later writes arrive.
  public var tombstonedAreas: Set<EntityID<Area>>

  /// Live (non-tombstoned) tags, keyed by id (DO-53).
  public var tags: [EntityID<Tag>: Tag]

  /// Ids of tags that have been tombstoned. Terminal: a tombstoned id never
  /// reappears in ``tags`` no matter what later writes arrive.
  public var tombstonedTags: Set<EntityID<Tag>>

  /// Live (non-tombstoned) action↔tag membership link rows, keyed by the
  /// membership's own id (DO-53) — **not** by `(actionID, tagID)`, since more
  /// than one live row can name the same pair (see
  /// ``SharedModels/TagMembership``'s OR-set discipline).
  public var tagMemberships: [EntityID<TagMembership>: TagMembership]

  /// Ids of tag-membership rows that have been tombstoned (untagged). Terminal:
  /// a tombstoned id never reappears in ``tagMemberships``.
  public var tombstonedTagMemberships: Set<EntityID<TagMembership>>

  /// Live (non-tombstoned) energy options, keyed by id (DO-52).
  public var energyOptions: [EntityID<EnergyOption>: EnergyOption]

  /// Ids of energy options that have been tombstoned. Terminal: a tombstoned
  /// id never reappears in ``energyOptions``.
  public var tombstonedEnergyOptions: Set<EntityID<EnergyOption>>

  /// Live (non-tombstoned) blocks links, keyed by id (DO-51).
  public var blocksLinks: [EntityID<BlocksLink>: BlocksLink]

  /// Ids of blocks links that have been tombstoned. Terminal: a tombstoned id
  /// never reappears in ``blocksLinks``.
  public var tombstonedBlocksLinks: Set<EntityID<BlocksLink>>

  /// Live (non-tombstoned) relates-to links, keyed by id (DO-51).
  public var relatesToLinks: [EntityID<RelatesToLink>: RelatesToLink]

  /// Ids of relates-to links that have been tombstoned. Terminal: a
  /// tombstoned id never reappears in ``relatesToLinks``.
  public var tombstonedRelatesToLinks: Set<EntityID<RelatesToLink>>

  /// Live (non-tombstoned) presets, keyed by id (DO-35).
  public var presets: [EntityID<Preset>: Preset]

  /// Ids of presets that have been tombstoned. Terminal: a tombstoned id
  /// never reappears in ``presets``.
  public var tombstonedPresets: Set<EntityID<Preset>>

  public init(
    actions: [EntityID<Action>: Action] = [:],
    tombstonedActions: Set<EntityID<Action>> = [],
    coefficients: [Priority: Double] = [:],
    dueCoefficient: Double? = nil,
    plannedCoefficient: Double? = nil,
    plannedBaseBoost: Double? = nil,
    plannedGrowthPerDay: Double? = nil,
    plannedCap: Double? = nil,
    triageModifierCoefficient: Double? = nil,
    blockingMagnitudeCoefficient: Double? = nil,
    projects: [EntityID<Project>: Project] = [:],
    tombstonedProjects: Set<EntityID<Project>> = [],
    areas: [EntityID<Area>: Area] = [:],
    tombstonedAreas: Set<EntityID<Area>> = [],
    tags: [EntityID<Tag>: Tag] = [:],
    tombstonedTags: Set<EntityID<Tag>> = [],
    tagMemberships: [EntityID<TagMembership>: TagMembership] = [:],
    tombstonedTagMemberships: Set<EntityID<TagMembership>> = [],
    energyOptions: [EntityID<EnergyOption>: EnergyOption] = [:],
    tombstonedEnergyOptions: Set<EntityID<EnergyOption>> = [],
    blocksLinks: [EntityID<BlocksLink>: BlocksLink] = [:],
    tombstonedBlocksLinks: Set<EntityID<BlocksLink>> = [],
    relatesToLinks: [EntityID<RelatesToLink>: RelatesToLink] = [:],
    tombstonedRelatesToLinks: Set<EntityID<RelatesToLink>> = [],
    presets: [EntityID<Preset>: Preset] = [:],
    tombstonedPresets: Set<EntityID<Preset>> = []
  ) {
    self.actions = actions
    self.tombstonedActions = tombstonedActions
    self.coefficients = coefficients
    self.dueCoefficient = dueCoefficient
    self.plannedCoefficient = plannedCoefficient
    self.plannedBaseBoost = plannedBaseBoost
    self.plannedGrowthPerDay = plannedGrowthPerDay
    self.plannedCap = plannedCap
    self.triageModifierCoefficient = triageModifierCoefficient
    self.blockingMagnitudeCoefficient = blockingMagnitudeCoefficient
    self.projects = projects
    self.tombstonedProjects = tombstonedProjects
    self.areas = areas
    self.tombstonedAreas = tombstonedAreas
    self.tags = tags
    self.tombstonedTags = tombstonedTags
    self.tagMemberships = tagMemberships
    self.tombstonedTagMemberships = tombstonedTagMemberships
    self.energyOptions = energyOptions
    self.tombstonedEnergyOptions = tombstonedEnergyOptions
    self.blocksLinks = blocksLinks
    self.tombstonedBlocksLinks = tombstonedBlocksLinks
    self.relatesToLinks = relatesToLinks
    self.tombstonedRelatesToLinks = tombstonedRelatesToLinks
    self.presets = presets
    self.tombstonedPresets = tombstonedPresets
  }

  /// Live actions as an array, ordered by creation time (then id) for a stable,
  /// deterministic sequence. This is *not* urgency order — ranking is the
  /// UrgencyEngine's responsibility.
  public var liveActions: [Action] {
    actions.values.sorted { lhs, rhs in
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
      return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }
  }

  /// Live projects as an array, ordered by creation time (then id) for a stable,
  /// deterministic sequence — mirroring ``liveActions``.
  public var liveProjects: [Project] {
    projects.values.sorted { lhs, rhs in
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
      return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }
  }

  /// Live areas as an array, ordered by creation time (then id) for a stable,
  /// deterministic sequence — mirroring ``liveActions``.
  public var liveAreas: [Area] {
    areas.values.sorted { lhs, rhs in
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
      return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }
  }

  /// Live tags as an array, ordered by creation time (then id) for a stable,
  /// deterministic sequence — mirroring ``liveActions`` (DO-53).
  public var liveTags: [Tag] {
    tags.values.sorted { lhs, rhs in
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
      return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }
  }

  /// The distinct set of tags a live action currently carries — the read side
  /// of the OR-set discipline ``SharedModels/TagMembership`` documents: every
  /// live membership row naming `actionID`, collapsed to its `tagID`s so a
  /// concurrent double-add (two devices independently tagging the same pair)
  /// reads back as a single membership rather than a duplicate.
  public func tagIDs(for actionID: EntityID<Action>) -> Set<EntityID<Tag>> {
    Set(tagMemberships.values.filter { $0.actionID == actionID }.map(\.tagID))
  }

  /// The live membership row ids naming this exact `(actionID, tagID)` pair —
  /// what a caller must delete **all** of to fully untag the pair (see
  /// ``SharedModels/TagMembership``). Ordinarily zero or one; more than one
  /// only when two devices independently tagged the same pair while offline.
  public func tagMembershipIDs(
    actionID: EntityID<Action>,
    tagID: EntityID<Tag>
  ) -> Set<EntityID<TagMembership>> {
    Set(tagMemberships.values.filter { $0.actionID == actionID && $0.tagID == tagID }.map(\.id))
  }

  /// Live energy options in display order (DO-52): ascending `sortIndex`,
  /// then `createdAt`, then `id` — the tiebreak two concurrently-set equal
  /// indexes (a reorder racing on two offline devices) need so the order is
  /// still deterministic and doesn't flap between reads.
  public var liveEnergyOptions: [EnergyOption] {
    energyOptions.values.sorted { lhs, rhs in
      if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
      return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }
  }

  /// The whole synced coefficient config assembled into one raw, default-free
  /// value (DO-43) — the reference-materializer counterpart to the client's
  /// ``DatabaseClient/coefficientConfigSnapshot(in:)`` accessor; the two must
  /// always agree (see the parity tests).
  public var coefficientConfig: CoefficientConfigSnapshot {
    CoefficientConfigSnapshot(
      priorityCoefficients: coefficients,
      dueCoefficient: dueCoefficient,
      plannedCoefficient: plannedCoefficient,
      plannedBaseBoost: plannedBaseBoost,
      plannedGrowthPerDay: plannedGrowthPerDay,
      plannedCap: plannedCap,
      triageModifierCoefficient: triageModifierCoefficient,
      blockingMagnitudeCoefficient: blockingMagnitudeCoefficient
    )
  }

  /// Live blocks links, as an array — the collection
  /// ``SharedModels/blocking(from:)``/``SharedModels/blockedBy(_:)`` query
  /// (DO-51). No ordering guarantee beyond dictionary iteration; adjacency
  /// consumers don't need one.
  public var liveBlocksLinks: [BlocksLink] { Array(blocksLinks.values) }

  /// Live relates-to links, as an array (DO-51) — mirroring
  /// ``liveBlocksLinks``.
  public var liveRelatesToLinks: [RelatesToLink] { Array(relatesToLinks.values) }

  /// Live presets in display order (DO-35): ascending `sortIndex`, then `id`
  /// — mirroring ``liveEnergyOptions``'s tie-break discipline for a
  /// concurrent equal-index reorder, minus the `createdAt` leg: unlike
  /// ``SharedModels/EnergyOption``, a ``ViewSpec/Preset`` carries no
  /// creation timestamp (see its doc comment), so `id` alone breaks a tie.
  public var livePresets: [Preset] {
    presets.values.sorted { lhs, rhs in
      if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
      return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }
  }

  /// Every live entity transitively filed under `node` in the containment tree
  /// (PRD §8.1) — actions and sub-projects under a project; actions,
  /// sub-projects, and sub-areas under an area (recursing into each sub-area's
  /// own projects/actions/areas in turn). This is the one graph walk both
  /// DO-39 (``SharedMutations/MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``,
  /// "does *any* descendant remain non-terminal") and DO-19
  /// (``SharedMutations/CascadeDelete``, "tombstone *every* descendant") need —
  /// the two differ only in how they filter/consume this same set, never in how
  /// they walk it, so the walk itself lives in exactly one place.
  ///
  /// **Deliberately does not stop descending at an already-terminal
  /// intermediate node.** A Cancelled sub-project can still hold a live To Do
  /// action (nothing here — or anywhere else in this codebase — auto-cancels a
  /// container's children when the container itself goes terminal; that is
  /// exactly what ``SharedMutations/CascadeResolution`` exists to do
  /// explicitly, on request). So a terminal sub-project does not "shield" its
  /// own non-terminal descendants from a terminal-transition check on some
  /// ancestor further up: PRD §8.4 says a container "cannot move to a terminal
  /// status... while it has non-terminal descendants," with no carve-out for
  /// descendants reached only through an already-resolved branch. Walking
  /// through every node regardless of its own terminality is what makes that
  /// reading correct, and it is the same discipline ``CascadeResolution``
  /// relies on to guarantee that resolving every element of this set is always
  /// sufficient to unblock the ancestor's own transition.
  ///
  /// Bounded by a `visited` guard exactly like ``MutationValidation/cycleReason(_:currentAction:containerParent:)``'s
  /// ancestor walk: containment is guaranteed acyclic by that same cycle check,
  /// so revisiting a node here can only mean a corrupt stored state predating
  /// it, and the guard stops the walk rather than looping forever.
  public func liveDescendants(of node: ContainerNode) -> [ContainmentDescendant] {
    var visited: Set<UUID> = []
    return liveDescendants(of: node, visited: &visited)
  }

  private func liveDescendants(
    of node: ContainerNode,
    visited: inout Set<UUID>
  ) -> [ContainmentDescendant] {
    guard visited.insert(node.id).inserted else { return [] }
    switch node {
    case .project(let id): return liveDescendants(ofProject: id, visited: &visited)
    case .area(let id): return liveDescendants(ofArea: id, visited: &visited)
    }
  }

  /// Actions and sub-projects filed directly under `id`, plus each
  /// sub-project's own descendants in turn. Areas never nest under a project
  /// (PRD §8.1), so a project's descendant set is actions and projects only.
  private func liveDescendants(
    ofProject id: EntityID<Project>,
    visited: inout Set<UUID>
  ) -> [ContainmentDescendant] {
    var result: [ContainmentDescendant] = []
    for action in liveActions where action.parent == .project(id) {
      result.append(.action(action.id, action.status))
    }
    for project in liveProjects where project.parent == .project(id) {
      result.append(.project(project.id, project.status))
      result.append(contentsOf: liveDescendants(of: .project(project.id), visited: &visited))
    }
    return result
  }

  /// Actions and projects filed directly under area `id`, plus every sub-area
  /// nested under it (and, recursively, each sub-area's own actions/projects/
  /// sub-areas). An area may parent an action or a project directly (PRD
  /// §8.1's "file into an area now, process later"), not only via a project,
  /// so both must be scanned at every level.
  private func liveDescendants(
    ofArea id: EntityID<Area>,
    visited: inout Set<UUID>
  ) -> [ContainmentDescendant] {
    var result: [ContainmentDescendant] = []
    for action in liveActions where action.parent == .area(id) {
      result.append(.action(action.id, action.status))
    }
    for project in liveProjects where project.parent == .area(id) {
      result.append(.project(project.id, project.status))
      result.append(contentsOf: liveDescendants(of: .project(project.id), visited: &visited))
    }
    for area in liveAreas where area.parent == id {
      result.append(.area(area.id, area.status))
      result.append(contentsOf: liveDescendants(of: .area(area.id), visited: &visited))
    }
    return result
  }
}

/// One live entity reached by ``WorldState/liveDescendants(of:)``'s containment
/// walk, kind-tagged with the status a caller needs without a second lookup —
/// DO-39's terminal-descendants check and DO-19's cascade-delete both consume
/// this set, filtering/mapping it differently (see that method's doc).
public enum ContainmentDescendant: Sendable, Equatable {
  case action(EntityID<Action>, ActionStatusCategory)
  case project(EntityID<Project>, ProjectStatusCategory)
  case area(EntityID<Area>, AreaStatusCategory)

  /// Whether this descendant's own status is terminal for its kind — the
  /// predicate ``SharedMutations/MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``
  /// filters on.
  public var isTerminal: Bool {
    switch self {
    case .action(_, let status): return status.isTerminal
    case .project(_, let status): return status.isTerminal
    case .area(_, let status): return status.isTerminal
    }
  }
}

extension WorldState {
  /// Replay an append-only log into materialized state, resolving conflicts by
  /// per-field last-writer-wins.
  ///
  /// The log is first put into the single total order last-writer-wins requires
  /// — server ``Mutation/sequence`` first, then client ``Mutation/timestamp``,
  /// then id (see the module doc) — and then folded oldest-to-newest, so each
  /// later write simply overwrites the field it touches. Passing the same
  /// mutations in any input order yields the same result.
  public static func materialize(_ mutations: [Mutation]) -> WorldState {
    var state = WorldState()
    for mutation in totallyOrdered(mutations) { state.apply(mutation) }
    return state
  }

  /// Order a log the way last-writer-wins reads it: ordered writes ascending by
  /// sequence, then all still-unordered (optimistic) writes after them, ties
  /// broken by timestamp and finally by id.
  static func totallyOrdered(_ mutations: [Mutation]) -> [Mutation] {
    mutations.sorted { lhs, rhs in
      switch (lhs.sequence, rhs.sequence) {
      case (let left?, let right?) where left != right: return left < right
      case (_?, nil): return true
      case (nil, _?): return false
      default:
        // Both ordered with equal sequence (shouldn't happen), or both
        // unordered: fall back to the field-timestamp tiebreak, then id.
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
        return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
      }
    }
  }

  /// Fold a single mutation into the state. Assumes it is applied in
  /// total order (see ``materialize(_:)``).
  ///
  /// Public so a ``MutationStore`` can maintain a running projection
  /// incrementally (one fold per accepted append) instead of replaying the
  /// whole log on every write — see ``ServerDatabase/InMemoryMutationStore``.
  ///
  /// The three op kinds route by the dimension that identifies the target
  /// entity, so a new ``EntityKind`` is a localized addition rather than a
  /// structural rewrite (see the extension recipe on ``Operation``):
  /// - **create** is per-kind at the `Operation` level (`createAction` today),
  ///   so a new create op is a new arm here that the compiler demands.
  /// - **delete** carries no payload, so it routes on ``Mutation/entityKind``
  ///   via ``applyDelete(entityID:kind:)`` — the one place a fold learns a new
  ///   kind can be tombstoned.
  /// - **setFields** routes on each ``FieldChange`` case, which already names a
  ///   single entity kind, delegating to that kind's per-field applier.
  public mutating func apply(_ mutation: Mutation) {
    switch mutation.operation {
    case .createAction(let action):
      guard mutation.entityKind == .action else { return }
      applyCreate(action, entityID: mutation.entityID)

    case .createProject(let project):
      guard mutation.entityKind == .project else { return }
      applyCreate(project, entityID: mutation.entityID)

    case .createArea(let area):
      guard mutation.entityKind == .area else { return }
      applyCreate(area, entityID: mutation.entityID)

    case .createTag(let tag):
      guard mutation.entityKind == .tag else { return }
      applyCreate(tag, entityID: mutation.entityID)

    case .createTagMembership(let membership):
      guard mutation.entityKind == .tagMembership else { return }
      applyCreate(membership, entityID: mutation.entityID)

    case .createEnergyOption(let option):
      guard mutation.entityKind == .energyOption else { return }
      applyCreate(option, entityID: mutation.entityID)

    case .createBlocksLink(let link):
      guard mutation.entityKind == .blocksLink else { return }
      applyCreate(link, entityID: mutation.entityID)

    case .createRelatesToLink(let link):
      guard mutation.entityKind == .relatesToLink else { return }
      applyCreate(link, entityID: mutation.entityID)

    case .createPreset(let preset):
      guard mutation.entityKind == .preset else { return }
      applyCreate(preset, entityID: mutation.entityID)

    case .setFields(let changes):
      // Drop any field whose owning kind disagrees with the envelope's
      // ``EntityKind``. The client and server SQL folds each guard the same way
      // (`guard kind == .project` … before touching a projection), and the
      // malformed pass rejects such a mispaired write upstream — so the
      // reference materializer must drop it too, or a hand-built mutation whose
      // kind and field disagree would leave WorldState diverged from both folds.
      for change in changes where change.owningKind == mutation.entityKind {
        apply(change, entityID: mutation.entityID)
      }

    case .delete: applyDelete(entityID: mutation.entityID, kind: mutation.entityKind)

    case .convertToProject:
      guard mutation.entityKind == .action else { return }
      applyConvertToProject(entityID: mutation.entityID)

    case .convertToAction:
      guard mutation.entityKind == .project else { return }
      applyConvertToAction(entityID: mutation.entityID)
    }
  }

  /// Route a tombstone to the projection for its ``EntityKind``. Switching
  /// exhaustively means adding a kind adds one arm here (the compiler flags the
  /// gap); existing kinds' logic is untouched.
  ///
  /// Tombstoning by id only: nothing here reaches into rows that *reference*
  /// the deleted entity. Deleting a Tag leaves any live ``TagMembership`` row
  /// naming it in place (``tagIDs(for:)`` keeps returning the dead tag's id);
  /// deleting an ``EnergyOption`` leaves any ``Action/energy`` still pointing
  /// at it; deleting a Project/Action leaves any ``BlocksLink``/``RelatesToLink``
  /// endpoint naming it "live" per ``liveBlocksLinks``/``liveRelatesToLinks``.
  ///
  /// **This stays true by design (DO-113 decided, not merely deferred).** The
  /// characterization tests in SharedMutationsTests.swift (search "dangling
  /// reference") still pin exactly this behavior for a *bare* delete folded
  /// alone — that is correct, permanent, and not a gap to someday close here.
  /// DO-113's answer is a mint-time cascade, not a fold change: deleting an
  /// entity mints its own extra cleanup mutations (tombstone the referencing
  /// membership/link row, or clear the scalar field) *ahead of* the delete
  /// itself — see ``ReferenceCascade`` for the full two-sided contract (its
  /// create-side counterpart, rejecting a *fresh* reference to an
  /// already-tombstoned entity, is
  /// ``MutationValidation/referenceIntegrityReason(_:referencedStatus:rejectAbsentReference:)``).
  /// Every entity delete a caller mints through ``ReferenceCascade`` or
  /// ``CascadeDelete`` therefore never actually reaches this function without
  /// its references already cleaned up in the same batch; a caller that mints
  /// a bare `Mutation.deleteTag`/`.deleteAction`/etc. directly (bypassing
  /// those helpers) is the one case that can still produce a dangling
  /// reference — which is exactly what the characterization tests exercise on
  /// purpose, to keep this function's own narrowness visible and pinned.
  private mutating func applyDelete(entityID: UUID, kind: EntityKind) {
    switch kind {
    case .action:
      let id = EntityID<Action>(rawValue: entityID)
      actions[id] = nil
      tombstonedActions.insert(id)

    case .project:
      let id = EntityID<Project>(rawValue: entityID)
      projects[id] = nil
      tombstonedProjects.insert(id)

    case .area:
      let id = EntityID<Area>(rawValue: entityID)
      areas[id] = nil
      tombstonedAreas.insert(id)

    case .tag:
      let id = EntityID<Tag>(rawValue: entityID)
      tags[id] = nil
      tombstonedTags.insert(id)

    case .tagMembership:
      let id = EntityID<TagMembership>(rawValue: entityID)
      tagMemberships[id] = nil
      tombstonedTagMemberships.insert(id)

    case .energyOption:
      let id = EntityID<EnergyOption>(rawValue: entityID)
      energyOptions[id] = nil
      tombstonedEnergyOptions.insert(id)

    case .blocksLink:
      let id = EntityID<BlocksLink>(rawValue: entityID)
      blocksLinks[id] = nil
      tombstonedBlocksLinks.insert(id)

    case .relatesToLink:
      let id = EntityID<RelatesToLink>(rawValue: entityID)
      relatesToLinks[id] = nil
      tombstonedRelatesToLinks.insert(id)

    case .preset:
      let id = EntityID<Preset>(rawValue: entityID)
      presets[id] = nil
      tombstonedPresets.insert(id)

    case .coefficientConfig:
      // The coefficient config has no create/delete lifecycle; nothing to
      // tombstone. (Validation rejects such a delete as malformed upstream.)
      break
    }
  }

  /// Route one field write to the projection that owns its field, via
  /// ``FieldChange/routed`` — which hands each applier a per-kind field enum,
  /// so the applier is exhaustive over only its own fields and a mispaired
  /// write cannot reach the wrong projection by construction.
  private mutating func apply(_ change: FieldChange, entityID: UUID) {
    switch change.routed {
    case .coefficientConfig(let field): applyCoefficientConfigField(field)
    case .action(let field): applyActionField(field, id: EntityID<Action>(rawValue: entityID))
    case .project(let field): applyProjectField(field, id: EntityID<Project>(rawValue: entityID))
    case .area(let field): applyAreaField(field, id: EntityID<Area>(rawValue: entityID))
    case .tag(let field): applyTagField(field, id: EntityID<Tag>(rawValue: entityID))
    case .energyOption(let field):
      applyEnergyOptionField(field, id: EntityID<EnergyOption>(rawValue: entityID))
    case .preset(let field): applyPresetField(field, id: EntityID<Preset>(rawValue: entityID))
    }
  }

  // MARK: - Coefficient-config projection (DO-43)

  /// Apply one coefficient-config field write. Unlike every other projection's
  /// applier, this one never guards on "has the entity been created yet" —
  /// the coefficient config has no create lifecycle (see ``CoefficientConfig``),
  /// so its first `setFields` write is what brings each field into existence.
  private mutating func applyCoefficientConfigField(_ field: FieldChange.CoefficientConfigField) {
    switch field {
    case .priority(let priority, let value): coefficients[priority] = value
    case .due(let value): dueCoefficient = value
    case .plannedCoefficient(let value): plannedCoefficient = value
    case .plannedBaseBoost(let value): plannedBaseBoost = value
    case .plannedGrowthPerDay(let value): plannedGrowthPerDay = value
    case .plannedCap(let value): plannedCap = value
    case .triageModifier(let value): triageModifierCoefficient = value
    case .blockingMagnitude(let value): blockingMagnitudeCoefficient = value
    }
  }

  // MARK: - Action projection

  /// Insert a freshly-created action. First-create-wins for a keyed entity: a
  /// create for an id that already holds a **live** row is a no-op (the
  /// existing row and all its fields are kept), and a create for a
  /// **tombstoned** id is likewise ignored — a tombstone is terminal.
  ///
  /// See ``applyCreate(_:entityID:)-(Preset,_)`` for why every id-keyed,
  /// non-OR-set kind (action/project/area/tag/energy-option/preset) folds a
  /// create this way and why the OR-set kinds (tag memberships, blocks/relates
  /// links) deliberately do not. For a normally-created action — a
  /// freshly-minted UUID — the live-duplicate branch is unreachable; it exists
  /// so a well-known-id seeding race (or a client bug reusing an id) converges
  /// on first-create-wins rather than clobbering the live row.
  private mutating func applyCreate(_ action: Action, entityID: UUID) {
    let id = EntityID<Action>(rawValue: entityID)
    guard !tombstonedActions.contains(id), actions[id] == nil else { return }
    actions[id] = action
  }

  /// Apply one action-field write. Dropped if the action is tombstoned or has
  /// not been created yet (a write can only lose to a tombstone or arrive before
  /// its create under a broken log).
  private mutating func applyActionField(_ field: FieldChange.ActionField, id: EntityID<Action>) {
    guard !tombstonedActions.contains(id), var action = actions[id] else { return }
    switch field {
    case .title(let value): action.title = value
    case .notes(let value): action.notes = value
    case .status(let value): action.status = value
    case .priority(let value): action.priority = value
    case .parent(let value): action.parent = value
    case .dueDate(let value): action.dueDate = value
    case .deferDate(let value): action.deferDate = value
    case .plannedDate(let value): action.plannedDate = value
    case .timeAvailable(let value): action.timeAvailable = value
    case .energy(let value): action.energy = value
    }
    actions[id] = action
  }

  // MARK: - Project projection

  /// Insert a freshly-created project. First-create-wins: a create on a live or
  /// tombstoned id is a no-op — mirroring ``applyCreate(_:entityID:)-(Action,_)``.
  private mutating func applyCreate(_ project: Project, entityID: UUID) {
    let id = EntityID<Project>(rawValue: entityID)
    guard !tombstonedProjects.contains(id), projects[id] == nil else { return }
    projects[id] = project
  }

  /// Apply one project-field write. Dropped if the project is tombstoned or has
  /// not been created yet — mirroring ``applyActionField(_:id:)``.
  private mutating func applyProjectField(_ field: FieldChange.ProjectField, id: EntityID<Project>)
  {
    guard !tombstonedProjects.contains(id), var project = projects[id] else { return }
    switch field {
    case .title(let value): project.title = value
    case .notes(let value): project.notes = value
    case .status(let value): project.status = value
    case .parent(let value): project.parent = value
    case .dueDate(let value): project.dueDate = value
    case .deferDate(let value): project.deferDate = value
    case .plannedDate(let value): project.plannedDate = value
    case .urgencyCoefficient(let value): project.urgencyCoefficient = value
    case .reviewChecklist(let value): project.reviewChecklist = value
    case .reviewFrequency(let value): project.reviewFrequency = value
    case .reviewDate(let value): project.reviewDate = value
    }
    projects[id] = project
  }

  // MARK: - Kind conversion (§8.4, JB-278)

  /// Convert a live action into a project **at the same id** (PRD §8.4): the
  /// entity leaves the action projection and re-materializes in the project
  /// projection under the identical UUID, so relationship links and sync
  /// history survive. The converted snapshot is derived from the action's
  /// current state via ``SharedModels/Project/init(converting:)`` — the single
  /// shared field mapping every fold uses.
  ///
  /// The decision itself — skip on a not-live source or a tombstoned
  /// destination — lives in ``convertOutcome(source:destinationTombstoned:mapping:)``,
  /// the seam every fold shares so their convert semantics cannot drift. A
  /// stale mutation of the vacated kind finds no live snapshot afterwards and
  /// is dropped by the existing per-field guards (server-side,
  /// ``MutationValidation`` rejects it as `unknownEntity` before it is ever
  /// ordered, so a server-ordered log never carries one).
  private mutating func applyConvertToProject(entityID: UUID) {
    let actionID = EntityID<Action>(rawValue: entityID)
    let projectID = EntityID<Project>(rawValue: entityID)
    switch convertOutcome(
      source: actions[actionID],
      destinationTombstoned: tombstonedProjects.contains(projectID),
      mapping: { Project(converting: $0) }
    ) {
    case .skip: return
    case .convert(let project):
      actions[actionID] = nil
      projects[projectID] = project
    }
  }

  /// Convert a live project into an action at the same id — the reverse of
  /// ``applyConvertToProject(entityID:)``, with the identical semantics and the
  /// shared mapping on ``SharedModels/Action/init(converting:)``.
  private mutating func applyConvertToAction(entityID: UUID) {
    let actionID = EntityID<Action>(rawValue: entityID)
    let projectID = EntityID<Project>(rawValue: entityID)
    switch convertOutcome(
      source: projects[projectID],
      destinationTombstoned: tombstonedActions.contains(actionID),
      mapping: { Action(converting: $0) }
    ) {
    case .skip: return
    case .convert(let action):
      projects[projectID] = nil
      actions[actionID] = action
    }
  }

  // MARK: - Area projection

  /// Insert a freshly-created area. First-create-wins: a create on a live or
  /// tombstoned id is a no-op — mirroring ``applyCreate(_:entityID:)-(Action,_)``.
  private mutating func applyCreate(_ area: Area, entityID: UUID) {
    let id = EntityID<Area>(rawValue: entityID)
    guard !tombstonedAreas.contains(id), areas[id] == nil else { return }
    areas[id] = area
  }

  /// Apply one area-field write. Dropped if the area is tombstoned or has not
  /// been created yet — mirroring ``applyActionField(_:id:)``.
  private mutating func applyAreaField(_ field: FieldChange.AreaField, id: EntityID<Area>) {
    guard !tombstonedAreas.contains(id), var area = areas[id] else { return }
    switch field {
    case .title(let value): area.title = value
    case .notes(let value): area.notes = value
    case .status(let value): area.status = value
    case .parent(let value): area.parent = value
    case .urgencyCoefficient(let value): area.urgencyCoefficient = value
    case .reviewChecklist(let value): area.reviewChecklist = value
    case .reviewFrequency(let value): area.reviewFrequency = value
    case .reviewDate(let value): area.reviewDate = value
    }
    areas[id] = area
  }

  // MARK: - Tag projection (DO-53)

  /// Insert a freshly-created tag. First-create-wins: a create on a live or
  /// tombstoned id is a no-op — mirroring ``applyCreate(_:entityID:)-(Action,_)``.
  private mutating func applyCreate(_ tag: Tag, entityID: UUID) {
    let id = EntityID<Tag>(rawValue: entityID)
    guard !tombstonedTags.contains(id), tags[id] == nil else { return }
    tags[id] = tag
  }

  /// Apply one tag-field write. Dropped if the tag is tombstoned or has not
  /// been created yet — mirroring ``applyActionField(_:id:)``.
  private mutating func applyTagField(_ field: FieldChange.TagField, id: EntityID<Tag>) {
    guard !tombstonedTags.contains(id), var tag = tags[id] else { return }
    switch field {
    case .name(let value): tag.name = value
    case .coefficient(let value): tag.coefficient = value
    }
    tags[id] = tag
  }

  // MARK: - Tag-membership projection (DO-53)

  /// Insert a freshly-created membership row. A tombstone is terminal, so a
  /// re-create at the same membership id is ignored — but note this is
  /// distinct from re-tagging the same `(actionID, tagID)` pair, which mints a
  /// *new* membership id and is therefore always live (see
  /// ``SharedModels/TagMembership``).
  ///
  /// **OR-set kind: a create on a *live* id overwrites** (W2), unlike the
  /// keyed kinds above — see ``applyCreate(_:entityID:)-(Preset,_)`` for why
  /// the two families differ. There is no `setFields` for a membership, so a
  /// live-duplicate id can only arise from a genuine id collision; the three
  /// folds still agree on last-write-wins for it.
  private mutating func applyCreate(_ membership: TagMembership, entityID: UUID) {
    let id = EntityID<TagMembership>(rawValue: entityID)
    guard !tombstonedTagMemberships.contains(id) else { return }
    tagMemberships[id] = membership
  }

  // MARK: - Energy-option projection (DO-52)

  /// Insert a freshly-created energy option. First-create-wins: a create on a
  /// live or tombstoned id is a no-op — mirroring
  /// ``applyCreate(_:entityID:)-(Action,_)``. This is one of the two shipped-
  /// default seeded kinds (with ``ViewSpec/Preset``, see
  /// ``applyCreate(_:entityID:)-(Preset,_)``), so the live-duplicate branch is
  /// exactly the DO-114 offline-seeding race this rule closes.
  private mutating func applyCreate(_ option: EnergyOption, entityID: UUID) {
    let id = EntityID<EnergyOption>(rawValue: entityID)
    guard !tombstonedEnergyOptions.contains(id), energyOptions[id] == nil else { return }
    energyOptions[id] = option
  }

  /// Apply one energy-option field write (rename or reorder). Dropped if the
  /// option is tombstoned or has not been created yet — mirroring
  /// ``applyActionField(_:id:)``.
  private mutating func applyEnergyOptionField(
    _ field: FieldChange.EnergyOptionField,
    id: EntityID<EnergyOption>
  ) {
    guard !tombstonedEnergyOptions.contains(id), var option = energyOptions[id] else { return }
    switch field {
    case .name(let value): option.name = value
    case .sortIndex(let value): option.sortIndex = value
    }
    energyOptions[id] = option
  }

  // MARK: - Blocks-link projection (DO-51)

  /// Insert a freshly-created blocks link. A tombstone is terminal, so a
  /// re-create at the same link id is ignored. No field appliers exist for
  /// this kind — see ``SharedModels/BlocksLink``.
  ///
  /// **OR-set kind: a create on a *live* id overwrites** (W2), unlike the
  /// keyed kinds — see ``applyCreate(_:entityID:)-(Preset,_)`` for why.
  private mutating func applyCreate(_ link: BlocksLink, entityID: UUID) {
    let id = EntityID<BlocksLink>(rawValue: entityID)
    guard !tombstonedBlocksLinks.contains(id) else { return }
    blocksLinks[id] = link
  }

  // MARK: - Relates-to-link projection (DO-51)

  /// Insert a freshly-created relates-to link. A tombstone is terminal, so a
  /// re-create at the same link id is ignored — mirroring the blocks-link
  /// applier above, including its OR-set live-duplicate overwrite (W2).
  private mutating func applyCreate(_ link: RelatesToLink, entityID: UUID) {
    let id = EntityID<RelatesToLink>(rawValue: entityID)
    guard !tombstonedRelatesToLinks.contains(id) else { return }
    relatesToLinks[id] = link
  }

  // MARK: - Preset projection (DO-35)

  /// Insert a freshly-created preset — the canonical statement of the
  /// **first-create-wins** rule every id-keyed, non-OR-set kind
  /// (action/project/area/tag/energy-option/preset) folds a create by.
  ///
  /// A create is applied **only when nothing already occupies the id** — not a
  /// live row (kept untouched, with all its fields) and not a tombstone (which
  /// is terminal). Concretely: first-create-wins, and later `setFields` wins.
  ///
  /// **Why this shape (DO-114).** For a keyed entity a create-on-live is only
  /// ever reachable one way: two devices independently seeding the same
  /// *well-known id* (``ViewSpec/Preset/today``, the default
  /// ``SharedModels/EnergyOption`` set) before their first sync — an ordinary
  /// create mints a fresh UUID and can never collide. The old fold upserted
  /// such a duplicate create *unconditionally*, so a default `create(Today)`
  /// arriving after the account's real (renamed) row silently clobbered the
  /// rename. Making create-on-live a no-op fixes that at the fold, and — since
  /// the create carries no unique content, only the shipped default — it makes
  /// the merge **order-independent**: whichever `create` sorts first in the
  /// total order materializes the row, every later duplicate no-ops, and the
  /// rename `setFields` lands on top regardless. The sync-then-seed ordering in
  /// ``AppFeature`` is thereby demoted from load-bearing to defense-in-depth.
  ///
  /// **Why the OR-set kinds differ.** Tag memberships and blocks/relates links
  /// (``applyCreate(_:entityID:)-(TagMembership,_)`` and the two link appliers)
  /// deliberately keep the create-on-live *overwrite* (a W2 decision): they
  /// carry no well-known ids and no `setFields`, so first-vs-last-write is
  /// unobservable except under a genuine id collision, where last-write-wins is
  /// the simpler rule the three folds already agree on.
  private mutating func applyCreate(_ preset: Preset, entityID: UUID) {
    let id = EntityID<Preset>(rawValue: entityID)
    guard !tombstonedPresets.contains(id), presets[id] == nil else { return }
    presets[id] = preset
  }

  /// Apply one preset-field write. Dropped if the preset is tombstoned or has
  /// not been created yet — mirroring ``applyActionField(_:id:)``.
  private mutating func applyPresetField(_ field: FieldChange.PresetField, id: EntityID<Preset>) {
    guard !tombstonedPresets.contains(id), var preset = presets[id] else { return }
    switch field {
    case .name(let value): preset.name = value
    case .view(let value): preset.view = value
    case .sortIndex(let value): preset.sortIndex = value
    }
    presets[id] = preset
  }
}
