import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// Addressing for the single per-user coefficient configuration.
///
/// v0.5 has exactly one coefficient config (one user, no auth), so it lives at a
/// fixed, well-known UUID rather than a generated one. Every
/// ``Mutation/setCoefficient(_:to:)`` targets this id.
public enum CoefficientConfig {
  /// The fixed entity id of the one coefficient-config row (`…C0EF`).
  public static let entityID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xC0, 0xEF))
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
  public var actions: [ID<Action>: Action]

  /// Ids of actions that have been tombstoned. Terminal: a tombstoned id never
  /// reappears in ``actions`` no matter what later writes arrive.
  public var tombstonedActions: Set<ID<Action>>

  /// The user's per-priority urgency multipliers, as last written.
  public var coefficients: [Priority: Double]

  public init(
    actions: [ID<Action>: Action] = [:], tombstonedActions: Set<ID<Action>> = [],
    coefficients: [Priority: Double] = [:]
  ) {
    self.actions = actions
    self.tombstonedActions = tombstonedActions
    self.coefficients = coefficients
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

    case .setFields(let changes):
      for change in changes { apply(change, entityID: mutation.entityID) }

    case .delete: applyDelete(entityID: mutation.entityID, kind: mutation.entityKind)
    }
  }

  /// Route a tombstone to the projection for its ``EntityKind``. Switching
  /// exhaustively means adding a kind adds one arm here (the compiler flags the
  /// gap); existing kinds' logic is untouched.
  private mutating func applyDelete(entityID: UUID, kind: EntityKind) {
    switch kind {
    case .action:
      let id = ID<Action>(rawValue: entityID)
      actions[id] = nil
      tombstonedActions.insert(id)

    case .coefficientConfig:
      // The coefficient config has no create/delete lifecycle; nothing to
      // tombstone. (Validation rejects such a delete as malformed upstream.)
      break
    }
  }

  /// Route one field write to the projection that owns its field. Each
  /// ``FieldChange`` case belongs to exactly one entity kind, so the field case
  /// *is* the routing key: a new kind's fields add arms here that delegate to
  /// that kind's applier, leaving every existing kind untouched.
  private mutating func apply(_ change: FieldChange, entityID: UUID) {
    switch change {
    case .coefficient(let priority, let value): coefficients[priority] = value

    case .title, .status, .priority, .parent, .dueDate, .deferDate, .plannedDate:
      applyActionField(change, id: ID<Action>(rawValue: entityID))
    }
  }

  // MARK: - Action projection

  /// Insert a freshly-created action. A tombstone is terminal, so a re-create of
  /// an already-deleted action is ignored.
  private mutating func applyCreate(_ action: Action, entityID: UUID) {
    let id = ID<Action>(rawValue: entityID)
    guard !tombstonedActions.contains(id) else { return }
    actions[id] = action
  }

  /// Apply one action-field write. Dropped if the action is tombstoned or has
  /// not been created yet (a write can only lose to a tombstone or arrive before
  /// its create under a broken log).
  private mutating func applyActionField(_ change: FieldChange, id: ID<Action>) {
    guard !tombstonedActions.contains(id), var action = actions[id] else { return }
    switch change {
    case .title(let value): action.title = value
    case .status(let value): action.status = value
    case .priority(let value): action.priority = value
    case .parent(let value): action.parent = value
    case .dueDate(let value): action.dueDate = value
    case .deferDate(let value): action.deferDate = value
    case .plannedDate(let value): action.plannedDate = value
    case .coefficient: return
    }
    actions[id] = action
  }
}
