import Foundation
import SharedMutations
import SharedUtilities
import Tagged

/// Why the server refused to order a single pushed ``SharedMutations/Mutation``.
///
/// Sync is optimistic: the client applies a write locally, then pushes it. If the
/// server rejects it the client must roll that write back — never silently
/// (PRD §8.10). This enum is the *reason* carried on the reject path so the
/// client can explain (and, later, react to) each rejection rather than just
/// dropping it.
///
/// It is `Codable` (it crosses the wire inside ``RejectedMutation``) and its raw
/// wire form is a tagged string, so adding a case is a non-breaking extension and
/// unknown future reasons still round-trip through ``other(_:)``.
public enum SyncRejectionReason: Codable, Sendable, Equatable, Hashable {
  /// Applying the mutation would introduce a parent/child cycle (e.g. an action
  /// made its own ancestor). Cycles are rejected, not silently broken.
  case cycle

  /// The mutation references an entity the server has already tombstoned; a
  /// deleted entity ignores all later writes and cannot be recreated
  /// (PRD §8.10).
  case tombstonedReference

  /// The mutation targets an entity the server has never seen — e.g. a
  /// `setFields` against an action that was never `create`d.
  case unknownEntity

  /// The operation is invalid for the target's ``SharedMutations/EntityKind``
  /// (e.g. a `createAction` op against the coefficient config).
  case malformedOperation

  /// The mutation would leave an action with no parent while its resulting
  /// status is non-Triage (PRD §8.1/§8.4). There are no floating actions:
  /// Triage is the only category in which an action may be parentless.
  case missingParent

  /// A rejection reason not covered by the cases above. Carries a
  /// human-readable detail and lets an older client decode a newer server's
  /// reason without failing.
  case other(String)
}

extension SyncRejectionReason {
  /// Lift a ``SharedMutations/MutationRejectionReason`` — the
  /// ``ServerDatabase/MutationStore``'s pure, storage-layer verdict (JB-260) —
  /// into the wire reason a ``RejectedMutation`` carries.
  public init(_ reason: MutationRejectionReason) {
    switch reason {
    case .tombstonedReference: self = .tombstonedReference
    case .unknownEntity: self = .unknownEntity
    case .malformedOperation: self = .malformedOperation
    case .missingParent: self = .missingParent
    case .cycle: self = .cycle
    }
  }
}

/// A single mutation the server refused, paired with the reason.
///
/// The push response returns these alongside the accepted ids so the client can
/// match each rejection back to the local write it must roll back (keyed by
/// ``SharedMutations/Mutation/id``).
public struct RejectedMutation: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// The id of the pushed ``SharedMutations/Mutation`` that was rejected.
  public var id: ID<Mutation>

  /// Why it was rejected.
  public var reason: SyncRejectionReason

  public init(id: ID<Mutation>, reason: SyncRejectionReason) {
    self.id = id
    self.reason = reason
  }
}
