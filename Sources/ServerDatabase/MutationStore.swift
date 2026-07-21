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

/// One mutation from a push batch that the server refused to order, paired
/// with why (JB-260). See ``MutationStore/appendBatch(_:)``.
public struct RejectedAppend: Sendable, Equatable {
  public var id: EntityID<Mutation>
  public var reason: MutationRejectionReason

  public init(id: EntityID<Mutation>, reason: MutationRejectionReason) {
    self.id = id
    self.reason = reason
  }
}

/// The result of ``MutationStore/appendBatch(_:)``: every input mutation ends
/// up in exactly one of these two lists (JB-260, PRD §8.10) — never both, never
/// neither. Accepted mutations are stamped with their assigned sequence, in
/// input order; rejected ones carry the reason and never touched materialized
/// state or got a sequence, so a reject can't corrupt the log.
public struct BatchAppendResult: Sendable, Equatable {
  public var accepted: [Mutation]
  public var rejected: [RejectedAppend]

  public init(accepted: [Mutation], rejected: [RejectedAppend]) {
    self.accepted = accepted
    self.rejected = rejected
  }
}

public protocol MutationStore: Sendable {
  /// Append `mutation` to the log, assign it the next server sequence, and
  /// materialize its effect. Returns the mutation stamped with its assigned
  /// ``SharedMutations/Mutation/sequence``. Idempotent by
  /// ``SharedMutations/Mutation/id``.
  ///
  /// Throws ``MutationStoreError/rejected(_:)`` if the mutation fails
  /// ``SharedMutations/MutationValidation`` (JB-260) — e.g. it references a
  /// tombstoned or unknown entity. A rejected mutation is never appended and
  /// never materialized.
  @discardableResult func append(_ mutation: Mutation) async throws -> Mutation

  /// Append a whole push batch in **one ordered transaction** (PRD §8.10).
  ///
  /// Each mutation is independently validated (JB-260,
  /// ``SharedMutations/MutationValidation``) against the materialized state as
  /// of its turn in the batch: a mutation that references a tombstoned or
  /// unknown entity lands in ``BatchAppendResult/rejected`` instead of being
  /// ordered, while the rest of the batch still lands as one contiguous,
  /// totally-ordered block. Because sequences are assigned in array order and
  /// each materialization write is applied in that same order, a straight
  /// per-field overwrite realizes per-field last-writer-wins with the server
  /// sequence as the tiebreak (see ``SharedMutations/WorldState``).
  ///
  /// Idempotent per ``SharedMutations/Mutation/id``: a mutation already in the log
  /// (from an earlier push or earlier in this same batch) keeps its original
  /// sequence and is not re-validated or re-applied.
  @discardableResult func appendBatch(_ mutations: [Mutation]) async throws -> BatchAppendResult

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
  func materializedAction(id: EntityID<Action>) async throws -> Action?

  /// The current materialized state of every live (non-tombstoned) project, in a
  /// stable order (creation time, then id) — mirroring ``materializedActions()``.
  func materializedProjects() async throws -> [Project]

  /// The current materialized state of one project, or `nil` if it is unknown or
  /// tombstoned.
  func materializedProject(id: EntityID<Project>) async throws -> Project?

  /// The current materialized state of every live (non-tombstoned) area, in a
  /// stable order (creation time, then id) — mirroring ``materializedActions()``.
  func materializedAreas() async throws -> [Area]

  /// The current materialized state of one area, or `nil` if it is unknown or
  /// tombstoned.
  func materializedArea(id: EntityID<Area>) async throws -> Area?
}

/// Failures the ``MutationStore`` can surface that are not raw driver errors.
public enum MutationStoreError: Error, Sendable, Equatable {
  /// The database accepted the log insert but returned no `sequence`, so the
  /// mutation could not be stamped with its server order.
  case sequenceNotReturned

  /// A stored payload could not be decoded back into a value — the row is
  /// corrupt or was written by an incompatible schema version.
  case corruptRow(String)

  /// ``append(_:)`` refused the mutation per ``SharedMutations/MutationValidation``
  /// (JB-260). ``appendBatch(_:)`` never throws this — it reports per-mutation
  /// rejections in ``BatchAppendResult/rejected`` instead.
  case rejected(MutationRejectionReason)
}
