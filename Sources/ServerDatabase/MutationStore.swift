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
/// The maximum number of mutations a single ``MutationStore/mutations(since:)``
/// call returns.
///
/// A pull is a single bounded page, not an unbounded dump of the log (JB-259):
/// a client (or an "everything since the beginning" catch-up pull on a mature
/// log) must keep pulling — each time sending the cursor it just advanced to —
/// until a page comes back with fewer than this many mutations, meaning it has
/// reached the tail.
public let mutationPullPageSize = 500

public protocol MutationStore: Sendable {
  /// Append `mutation` to the log, assign it the next server sequence, and
  /// materialize its effect. Returns the mutation stamped with its assigned
  /// ``SharedMutations/Mutation/sequence``. Idempotent by
  /// ``SharedMutations/Mutation/id``.
  @discardableResult func append(_ mutation: Mutation) async throws -> Mutation

  /// Append a whole push batch in **one ordered transaction** (PRD §8.10).
  ///
  /// Every mutation is assigned the next server
  /// ``SharedMutations/Mutation/sequence`` in the order given and materialized —
  /// all atomically, so the batch either lands as one contiguous, totally-ordered
  /// block or not at all. Because sequences are assigned in array order and each
  /// materialization write is applied in that same order, a straight per-field
  /// overwrite realizes per-field last-writer-wins with the server sequence as the
  /// tiebreak (see ``SharedMutations/WorldState``).
  ///
  /// Idempotent per ``SharedMutations/Mutation/id``: a mutation already in the log
  /// (from an earlier push or earlier in this same batch) keeps its original
  /// sequence and is not re-applied. Returns each input mutation stamped with its
  /// server sequence, in the input order.
  @discardableResult func appendBatch(_ mutations: [Mutation]) async throws -> [Mutation]

  /// The next page of mutations strictly after `cursor`, ascending by
  /// ``SharedMutations/Mutation/sequence`` and bounded to at most
  /// ``mutationPullPageSize`` entries. Every returned mutation carries a non-nil
  /// sequence. A result shorter than ``mutationPullPageSize`` means the tail of
  /// the log has been reached; otherwise the caller must pull again with a cursor
  /// advanced past the last mutation in this page.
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
