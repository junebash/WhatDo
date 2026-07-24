import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import ViewSpec

/// An in-memory ``MutationStore`` for tests and previews.
///
/// Keeps the append-only log in an array and assigns sequences from a counter,
/// mirroring the server's total order. A running ``SharedMutations/WorldState``
/// is folded incrementally, one accepted append at a time, so this store is by
/// construction consistent with the reference materializer the whole system
/// agrees on — and validation (JB-260) always checks a mutation against exactly
/// what has actually been ordered so far.
public actor InMemoryMutationStore: MutationStore {
  private var log: [Mutation] = []
  private var nextSequence: Int
  private var state = WorldState()

  public init(startingSequence: Int = 1) { self.nextSequence = startingSequence }

  @discardableResult public func append(_ mutation: Mutation) async throws -> Mutation {
    switch orderAndAppend(mutation) {
    case .accepted(let ordered): return ordered
    case .rejected(let reason): throw MutationStoreError.rejected(reason)
    }
  }

  @discardableResult public func appendBatch(
    _ mutations: [Mutation]
  ) async throws -> BatchAppendResult {
    // No `await` inside the loop, so the actor runs the whole batch without
    // interleaving another task's append — the in-memory analogue of the
    // server's single ordered transaction.
    var accepted: [Mutation] = []
    var rejected: [RejectedAppend] = []
    for mutation in mutations {
      switch orderAndAppend(mutation) {
      case .accepted(let ordered): accepted.append(ordered)
      case .rejected(let reason): rejected.append(RejectedAppend(id: mutation.id, reason: reason))
      }
    }
    return BatchAppendResult(accepted: accepted, rejected: rejected)
  }

  private enum AppendOutcome {
    case accepted(Mutation)
    case rejected(MutationRejectionReason)
  }

  /// Assign the next sequence and append, or return the already-ordered entry if
  /// this id is already in the log (idempotency key is the mutation id) — an
  /// idempotent retry is never re-validated, so it can't be rejected by a status
  /// change its own first application caused (e.g. a retried delete after the
  /// entity it just tombstoned).
  ///
  /// Otherwise runs ``SharedMutations/MutationValidation`` (JB-260) against the
  /// running `state` before ordering: a mutation that references a tombstoned or
  /// unknown entity is rejected and never touches `log` or `state`.
  private func orderAndAppend(_ mutation: Mutation) -> AppendOutcome {
    if let existing = log.first(where: { $0.id == mutation.id }) { return .accepted(existing) }
    if let reason = MutationValidation.reject(
      mutation,
      targetStatus: targetStatus(of: mutation),
      currentAction: currentActionContainment(of: mutation),
      foreignStatus: { status(for: $0, entityID: mutation.entityID) },
      containerParent: { Self.containerParent(of: $0, in: state) },
      parentStatus: { Self.containerStatus(of: $0, in: state) },
      rejectAbsentParent: true,
      hasLiveChildren: { Self.hasLiveChildren(of: $0, in: state) },
      liveBlocksLinks: MutationValidation.mayCloseBlocksCycle(mutation)
        ? state.liveBlocksLinks : [],
      containmentParent: { Self.containmentParent(of: $0, in: state) },
      hasNonTerminalDescendant: { Self.hasNonTerminalDescendant(of: $0, in: state) },
      referencedStatus: { kind, id in status(for: kind, entityID: id) },
      rejectAbsentReference: true
    ) {
      return .rejected(reason)
    }
    var ordered = mutation
    ordered.sequence = nextSequence
    nextSequence += 1
    log.append(ordered)
    state.apply(ordered)
    return .accepted(ordered)
  }

  /// The materialized status of the entity `mutation` targets, per the running
  /// `state`. The coefficient config has no create/delete lifecycle, so it is
  /// always considered `.live`.
  private func targetStatus(of mutation: Mutation) -> EntityStatus {
    status(for: mutation.entityKind, entityID: mutation.entityID)
  }

  /// The materialized status of `kind`'s row at `entityID`, per the running
  /// `state` — the one table-lookup helper both ``targetStatus(of:)`` (the
  /// entity's own kind) and the FU-08 kind-occupancy pass (a *foreign* kind at
  /// the same id, via ``SharedMutations/MutationValidation/relevantForeignKinds(_:)``)
  /// share, so the three near-identical per-kind arms live in one place.
  private func status(for kind: EntityKind, entityID: UUID) -> EntityStatus {
    switch kind {
    case .coefficientConfig: return .live

    case .action:
      let id = EntityID<Action>(rawValue: entityID)
      if state.tombstonedActions.contains(id) { return .tombstoned }
      return state.actions[id] != nil ? .live : .unknown

    case .project:
      let id = EntityID<Project>(rawValue: entityID)
      if state.tombstonedProjects.contains(id) { return .tombstoned }
      return state.projects[id] != nil ? .live : .unknown

    case .area:
      let id = EntityID<Area>(rawValue: entityID)
      if state.tombstonedAreas.contains(id) { return .tombstoned }
      return state.areas[id] != nil ? .live : .unknown

    case .tag:
      let id = EntityID<Tag>(rawValue: entityID)
      if state.tombstonedTags.contains(id) { return .tombstoned }
      return state.tags[id] != nil ? .live : .unknown

    case .tagMembership:
      let id = EntityID<TagMembership>(rawValue: entityID)
      if state.tombstonedTagMemberships.contains(id) { return .tombstoned }
      return state.tagMemberships[id] != nil ? .live : .unknown

    case .energyOption:
      let id = EntityID<EnergyOption>(rawValue: entityID)
      if state.tombstonedEnergyOptions.contains(id) { return .tombstoned }
      return state.energyOptions[id] != nil ? .live : .unknown

    case .blocksLink:
      let id = EntityID<BlocksLink>(rawValue: entityID)
      if state.tombstonedBlocksLinks.contains(id) { return .tombstoned }
      return state.blocksLinks[id] != nil ? .live : .unknown

    case .relatesToLink:
      let id = EntityID<RelatesToLink>(rawValue: entityID)
      if state.tombstonedRelatesToLinks.contains(id) { return .tombstoned }
      return state.relatesToLinks[id] != nil ? .live : .unknown

    case .preset:
      let id = EntityID<Preset>(rawValue: entityID)
      if state.tombstonedPresets.contains(id) { return .tombstoned }
      return state.presets[id] != nil ? .live : .unknown
    }
  }

  /// The containment-relevant snapshot of the live action `mutation` targets, so
  /// ``SharedMutations/MutationValidation`` can evaluate a `setFields` batch
  /// against the resulting state (JB-276). `nil` for a non-action target or an
  /// action not currently live — a `createAction` carries its own snapshot, and
  /// an unknown/tombstoned target is caught by the existence pass first.
  private func currentActionContainment(of mutation: Mutation) -> ActionContainment? {
    guard mutation.entityKind == .action,
      let action = state.actions[EntityID<Action>(rawValue: mutation.entityID)]
    else { return nil }
    return ActionContainment(status: action.status, parent: action.parent)
  }

  /// The current parent of a container node, per `state` — the lookup
  /// ``SharedMutations/MutationValidation/cycleReason(_:containerParent:)``
  /// walks to detect a proposed reparent that would close a loop (JB-277).
  /// `nil` for a top-level (or not-yet-materialized) node, which ends the walk
  /// exactly as a genuine top-level container does.
  private static func containerParent(
    of node: ContainerNode,
    in state: WorldState
  ) -> ContainerNode? {
    switch node {
    case .project(let id): return state.projects[id]?.parent.map(ContainerNode.init)
    case .area(let id): return state.areas[id]?.parent.map(ContainerNode.area)
    }
  }

  /// The containment parent of any entity id, resolved by whichever kind is
  /// live at that id (project, area, or action) — the lookup
  /// ``SharedMutations/MutationValidation/blocksCycleReason(_:liveBlocksLinks:containmentParent:)``
  /// walks to detect a combined containment + `blocks` cycle (DO-87/DO-50).
  /// Resolving by id (not by an endpoint's stored kind label) keeps the walk
  /// correct even for a `blocks` endpoint whose kind went stale across a
  /// convert. `nil` for a top-level or not-live id, which ends the walk.
  private static func containmentParent(of id: UUID, in state: WorldState) -> ContainerNode? {
    if let project = state.projects[EntityID<Project>(rawValue: id)] {
      return project.parent.map(ContainerNode.init)
    }
    if let area = state.areas[EntityID<Area>(rawValue: id)] {
      return area.parent.map(ContainerNode.area)
    }
    if let action = state.actions[EntityID<Action>(rawValue: id)] {
      return action.parent.map(ContainerNode.init)
    }
    return nil
  }

  /// The materialized status of a container node, per the running `state` —
  /// mirroring ``targetStatus(of:)`` for the parent a non-Triage action write
  /// would file under, so ``SharedMutations/MutationValidation``'s containment
  /// pass can refuse a reference to a tombstoned parent (FU-02). Consults the
  /// tombstone sets first (a tombstone is terminal), then the live projection.
  private static func containerStatus(of node: ContainerNode, in state: WorldState) -> EntityStatus
  {
    switch node {
    case .project(let id):
      if state.tombstonedProjects.contains(id) { return .tombstoned }
      return state.projects[id] != nil ? .live : .unknown
    case .area(let id):
      if state.tombstonedAreas.contains(id) { return .tombstoned }
      return state.areas[id] != nil ? .live : .unknown
    }
  }

  /// Whether a container node still holds a live child, per the running
  /// `state` — the lookup
  /// ``SharedMutations/MutationValidation/orphanReason(_:hasLiveChildren:)``
  /// consults to refuse a `convertToAction` that would orphan the items filed
  /// under the project it strips away (FU-03). Only a project is ever a convert
  /// source, so `.area` (never converted, and area-parented only by areas) has
  /// no children to check here.
  private static func hasLiveChildren(of node: ContainerNode, in state: WorldState) -> Bool {
    switch node {
    case .project(let id):
      if state.actions.values.contains(where: { $0.parent == .project(id) }) { return true }
      return state.projects.values.contains { $0.parent == .project(id) }
    case .area: return false
    }
  }

  /// Whether `node` still has a live, non-terminal descendant anywhere in its
  /// containment subtree, per the running `state` — the lookup
  /// ``SharedMutations/MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``
  /// consults to refuse a `projectStatus`/`areaStatus` write into a terminal
  /// category while unresolved work remains under it (PRD §8.4, DO-39). Trivial
  /// here since `state` is already the whole materialized world — the recursive
  /// walk lives once, on ``SharedMutations/WorldState/liveDescendants(of:)``.
  private static func hasNonTerminalDescendant(of node: ContainerNode, in state: WorldState) -> Bool
  { state.liveDescendants(of: node).contains { !$0.isTerminal } }

  public func mutations(since cursor: PullCursor) async throws -> [Mutation] {
    let after = cursor.lastSequence ?? 0
    return log.filter { ($0.sequence ?? 0) > after }.sorted {
      ($0.sequence ?? 0) < ($1.sequence ?? 0)
    }.prefix(mutationPullPageSize).map { $0 }
  }

  public func materializedActions() async throws -> [Action] { state.liveActions }

  public func materializedAction(id: EntityID<Action>) async throws -> Action? { state.actions[id] }

  public func materializedProjects() async throws -> [Project] { state.liveProjects }

  public func materializedProject(id: EntityID<Project>) async throws -> Project? {
    state.projects[id]
  }

  public func materializedAreas() async throws -> [Area] { state.liveAreas }

  public func materializedArea(id: EntityID<Area>) async throws -> Area? { state.areas[id] }
}
