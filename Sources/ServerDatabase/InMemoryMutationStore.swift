import Foundation
import SharedModels
import SharedMutations
import SharedUtilities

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

  @discardableResult public func appendBatch(_ mutations: [Mutation]) async throws
    -> BatchAppendResult
  {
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
      mutation, targetStatus: targetStatus(of: mutation),
      currentAction: currentActionContainment(of: mutation),
      containerParent: { Self.containerParent(of: $0, in: state) })
    {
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
    switch mutation.entityKind {
    case .coefficientConfig: return .live

    case .action:
      let id = ID<Action>(rawValue: mutation.entityID)
      if state.tombstonedActions.contains(id) { return .tombstoned }
      return state.actions[id] != nil ? .live : .unknown

    case .project:
      let id = ID<Project>(rawValue: mutation.entityID)
      if state.tombstonedProjects.contains(id) { return .tombstoned }
      return state.projects[id] != nil ? .live : .unknown

    case .area:
      let id = ID<Area>(rawValue: mutation.entityID)
      if state.tombstonedAreas.contains(id) { return .tombstoned }
      return state.areas[id] != nil ? .live : .unknown
    }
  }

  /// The containment-relevant snapshot of the live action `mutation` targets, so
  /// ``SharedMutations/MutationValidation`` can evaluate a `setFields` batch
  /// against the resulting state (JB-276). `nil` for a non-action target or an
  /// action not currently live — a `createAction` carries its own snapshot, and
  /// an unknown/tombstoned target is caught by the existence pass first.
  private func currentActionContainment(of mutation: Mutation) -> ActionContainment? {
    guard mutation.entityKind == .action,
      let action = state.actions[ID<Action>(rawValue: mutation.entityID)]
    else { return nil }
    return ActionContainment(status: action.status, parent: action.parent)
  }

  /// The current parent of a container node, per `state` — the lookup
  /// ``SharedMutations/MutationValidation/cycleReason(_:containerParent:)``
  /// walks to detect a proposed reparent that would close a loop (JB-277).
  /// `nil` for a top-level (or not-yet-materialized) node, which ends the walk
  /// exactly as a genuine top-level container does.
  private static func containerParent(of node: ContainerNode, in state: WorldState)
    -> ContainerNode?
  {
    switch node {
    case .project(let id): return state.projects[id]?.parent.map(ContainerNode.init)
    case .area(let id): return state.areas[id]?.parent.map(ContainerNode.area)
    }
  }

  public func mutations(since cursor: PullCursor) async throws -> [Mutation] {
    let after = cursor.lastSequence ?? Int.min
    return log.filter { ($0.sequence ?? Int.min) > after }.sorted {
      ($0.sequence ?? Int.min) < ($1.sequence ?? Int.min)
    }.prefix(mutationPullPageSize).map { $0 }
  }

  public func materializedActions() async throws -> [Action] { state.liveActions }

  public func materializedAction(id: ID<Action>) async throws -> Action? { state.actions[id] }

  public func materializedProjects() async throws -> [Project] { state.liveProjects }

  public func materializedProject(id: ID<Project>) async throws -> Project? { state.projects[id] }

  public func materializedAreas() async throws -> [Area] { state.liveAreas }

  public func materializedArea(id: ID<Area>) async throws -> Area? { state.areas[id] }
}
