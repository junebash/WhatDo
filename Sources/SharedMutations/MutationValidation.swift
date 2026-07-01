import Foundation

/// The materialized status of the entity a ``Mutation`` targets, as far as
/// ``MutationValidation`` cares.
///
/// A store computes this by consulting its own materialized projection (an
/// in-memory ``WorldState`` fold, or a row lookup against Postgres) before
/// deciding whether to order the mutation.
public enum EntityStatus: Sendable, Equatable {
  /// The entity has never been created — no live snapshot, no tombstone.
  case unknown

  /// The entity exists and is live.
  case live

  /// The entity has been tombstoned. Terminal: it ignores every later write,
  /// including an attempted re-create.
  case tombstoned
}

/// Why a mutation is refused at apply time — the server-side counterpart to
/// ``EntityStatus`` that ``MutationValidation/reject(_:targetStatus:)`` returns.
///
/// This is JB-260's minimal reject path (PRD §8.10): a locally-valid mutation
/// can still be globally invalid once the server checks it against the
/// materialized world. Containment/`blocks` cycle detection (the PRD's
/// `.cycle` reason) is a documented stub for this slice — the slice has no
/// containment graph yet, so there is nothing to cycle-check — and is left for
/// a follow-up once projects/areas exist.
public enum MutationRejectionReason: Sendable, Equatable, Hashable {
  /// The mutation targets an entity the server has already tombstoned.
  case tombstonedReference

  /// The mutation targets an entity the server has never seen (e.g. a
  /// `setFields`/`delete` against an action that was never `create`d).
  case unknownEntity

  /// The operation is invalid for the target's ``EntityKind`` (e.g. a
  /// `createAction` op against the coefficient config, or a coefficient
  /// `FieldChange` against an action).
  case malformedOperation
}

/// Pure validation the server runs on a mutation **before** ordering it into
/// the log — the single reference rule every ``MutationStore`` implementation
/// applies, so an in-memory store and a Postgres-backed one can never disagree
/// about what a valid mutation looks like.
///
/// A rejected mutation never gets a ``Mutation/sequence`` and never touches
/// materialized state, so a reject can't corrupt the server's projection
/// (PRD §8.10 — rejects are never silent, and the log stays consistent).
public enum MutationValidation {
  /// `nil` if `mutation` may be applied given `targetStatus`; otherwise the
  /// reason it must be rejected.
  public static func reject(_ mutation: Mutation, targetStatus: EntityStatus)
    -> MutationRejectionReason?
  {
    if let malformed = malformedOperationReason(mutation) { return malformed }

    // The coefficient config is a single, implicit, always-live entity — it
    // has no create/delete lifecycle, so existence checks only apply to
    // actions.
    guard mutation.entityKind == .action else { return nil }

    switch targetStatus {
    case .tombstoned: return .tombstonedReference
    case .unknown:
      if case .createAction = mutation.operation { return nil }
      return .unknownEntity
    case .live: return nil
    }
  }

  private static func malformedOperationReason(_ mutation: Mutation) -> MutationRejectionReason? {
    switch (mutation.entityKind, mutation.operation) {
    case (.action, .createAction), (.action, .delete): return nil
    case (.action, .setFields(let changes)):
      return changes.contains(where: \.isCoefficientField) ? .malformedOperation : nil
    case (.coefficientConfig, .setFields(let changes)):
      return changes.contains(where: { !$0.isCoefficientField }) ? .malformedOperation : nil
    case (.coefficientConfig, .createAction), (.coefficientConfig, .delete):
      return .malformedOperation
    }
  }
}

extension FieldChange {
  fileprivate var isCoefficientField: Bool {
    if case .coefficient = self { return true }
    return false
  }
}
