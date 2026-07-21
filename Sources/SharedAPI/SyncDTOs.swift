import Foundation
import SharedMutations
import SharedUtilities
import Tagged

/// The body of a **push**: a batch of locally-minted mutations the client wants
/// the server to order and persist (PRD §8.10).
///
/// The mutations arrive with `sequence == nil` (unordered); the server assigns
/// each accepted one a total-order ``SharedMutations/Mutation/sequence``.
public struct PushRequest: Codable, Sendable, Equatable {
  /// The batch to upload, in the client's local order. Server ordering — not
  /// this array's order — is authoritative.
  public var mutations: [Mutation]

  public init(mutations: [Mutation]) { self.mutations = mutations }
}

/// The result of a **push**: which mutations the server ordered, which it
/// refused, and the new cursor.
///
/// Every id in the request appears in exactly one of ``accepted`` or
/// ``rejected``. The client advances its optimistic state for the accepted ones
/// and rolls back each rejected one, using ``RejectedMutation/reason`` to explain
/// why (PRD §8.10 — rejects are never silent).
public struct PushResponse: Codable, Sendable, Equatable {
  /// Ids of mutations the server accepted and totally-ordered.
  public var accepted: [EntityID<Mutation>]

  /// Mutations the server refused, each with its reason.
  public var rejected: [RejectedMutation]

  /// The cursor reflecting the highest server ``SharedMutations/Mutation/sequence``
  /// assigned to this batch, so the client can advance past its own just-ordered
  /// writes without re-pulling them. It only ever moves the client's cursor
  /// *forward* (merge by taking the max); a push that accepted nothing carries
  /// ``SharedMutations/PullCursor/initial`` and must not regress a client's
  /// existing cursor.
  public var cursor: PullCursor

  public init(accepted: [EntityID<Mutation>], rejected: [RejectedMutation], cursor: PullCursor) {
    self.accepted = accepted
    self.rejected = rejected
    self.cursor = cursor
  }
}

/// The body of a **pull**: "give me everything after what I've already seen."
///
/// The client sends its ``SharedMutations/PullCursor``; the server returns the
/// ordered tail of the log past it (PRD §8.10).
public struct PullRequest: Codable, Sendable, Equatable {
  /// How far through the server-ordered log this client has already read.
  public var cursor: PullCursor

  public init(cursor: PullCursor) { self.cursor = cursor }
}

/// The result of a **pull**: the ordered tail of the log plus the client's new
/// cursor.
///
/// ``mutations`` are in ascending ``SharedMutations/Mutation/sequence`` order and
/// all carry a non-nil sequence (the server has ordered them). ``cursor`` is the
/// bookmark to send on the next pull — it reflects the highest sequence in this
/// batch, so the client can persist it verbatim.
public struct PullResponse: Codable, Sendable, Equatable {
  /// The server-ordered mutations after the requested cursor, ascending.
  public var mutations: [Mutation]

  /// The cursor to send on the next pull.
  public var cursor: PullCursor

  public init(mutations: [Mutation], cursor: PullCursor) {
    self.mutations = mutations
    self.cursor = cursor
  }
}
