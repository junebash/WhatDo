import Foundation
import SharedModels
import SharedMutations
import SharedUtilities

/// The server's persistence boundary for the append-only mutation log.
///
/// The protocol keeps Postgres swappable (``PostgresMutationStore``) and the
/// server logic testable (``InMemoryMutationStore``). It exposes exactly the
/// three responsibilities the sync loop needs (PRD §8.10):
///
///   * **append an ordered mutation** — persist a locally-minted mutation to the
///     log, assign it the next server ``SharedMutations/Mutation/sequence`` in
///     the total order, and fold its effect into the materialized state, all
///     atomically. Appending the same ``SharedMutations/Mutation/id`` twice is
///     idempotent (the log entry is the idempotency key) and returns the already
///     assigned ordering.
///   * **read mutations since a cursor** — the pull: the ordered tail of the log
///     strictly after a ``SharedMutations/PullCursor``, ascending by sequence.
///   * **read materialized entity state** — the current per-field projection the
///     log folds into, so a reader need not replay the whole log.
public protocol MutationStore: Sendable {
  /// Append `mutation` to the log, assign it the next server sequence, and
  /// materialize its effect. Returns the mutation stamped with its assigned
  /// ``SharedMutations/Mutation/sequence``. Idempotent by
  /// ``SharedMutations/Mutation/id``.
  @discardableResult func append(_ mutation: Mutation) async throws -> Mutation

  /// The ordered mutations strictly after `cursor`, ascending by
  /// ``SharedMutations/Mutation/sequence``. Every returned mutation carries a
  /// non-nil sequence.
  func mutations(since cursor: PullCursor) async throws -> [Mutation]

  /// The current materialized state of every live (non-tombstoned) action, in a
  /// stable order (creation time, then id).
  func materializedActions() async throws -> [Action]

  /// The current materialized state of one action, or `nil` if it is unknown or
  /// tombstoned.
  func materializedAction(id: ID<Action>) async throws -> Action?
}

/// Failures the ``MutationStore`` can surface that are not raw driver errors.
public enum MutationStoreError: Error, Sendable, Equatable {
  /// The database accepted the log insert but returned no `sequence`, so the
  /// mutation could not be stamped with its server order.
  case sequenceNotReturned

  /// A stored payload could not be decoded back into a value — the row is
  /// corrupt or was written by an incompatible schema version.
  case corruptRow(String)
}
