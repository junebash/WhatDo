import Foundation
import SharedModels
import SharedUtilities

/// Builds the per-child tombstone mutations a container delete cascades into
/// (PRD §8.10, DO-19): "Deleting a container cascades: all descendants are
/// deleted recursively, propagated as individual per-child tombstone
/// mutations (not a parent-only tombstone clients must infer from). Cascade is
/// the only delete."
///
/// This is deliberately a **mutation-minting** helper, not a fold change:
/// ``WorldState/applyDelete(entityID:kind:)`` stays exactly as narrow as it is
/// today (tombstone-by-id-only, no reach-through to referencing rows — see its
/// doc comment), and the three folds (the reference materializer, the client's
/// SQL fold, the server's SQL fold) are untouched. Cascading here instead means
/// every descendant gets its own ordinary ``Mutation/deleteAction(_:id:author:timestamp:sequence:)``-shaped
/// entry in the log — a real, replayable, per-entity tombstone each device can
/// see and pull, not a derived side effect a client would have to reconstruct
/// by re-walking containment on every replay. That is also what makes the
/// confirmation dialog's "N items will be deleted" honest: the count is the
/// actual number of log entries this cascade will write, not an estimate.
///
/// Pushing the returned list through ``ServerDatabase/MutationStore/appendBatch(_:)``
/// gets it "one ordered transaction" (that protocol's own phrasing) — the
/// closest this architecture comes to atomicity for a multi-mutation write, and
/// sufficient here because every entry is an unconditional tombstone: nothing
/// in ``SharedMutations/MutationValidation`` can reject a `delete` against a
/// still-live target (see ``MutationValidation/existenceReason(_:targetStatus:)``),
/// so a partial-acceptance outcome cannot arise from this specific batch shape
/// the way it could for a batch mixing creates/writes with varied
/// preconditions.
public enum CascadeDelete {
  /// The delete mutations that cascade `node`'s removal: one per live
  /// descendant (``SharedMutations/WorldState/liveDescendants(of:)`` — every
  /// kind, **regardless of its own status**, since delete tombstones
  /// unconditionally and a terminal descendant is exactly as "still there" as
  /// a non-terminal one until this cascade runs), followed by `node`'s own
  /// delete last.
  ///
  /// Descendants-first, target-last is not load-bearing for correctness (a
  /// plain `delete` has no live-children precondition to satisfy — unlike the
  /// terminal-transition case ``CascadeResolution`` feeds, ordering here is
  /// purely narrative: the log reads as "the contents went first, then the
  /// container that held them," matching how a human would describe the
  /// cascade rather than an arbitrary tombstone order.
  ///
  /// `author`/`timestamp` are shared across the whole returned batch (one
  /// cascade, one wall-clock instant, one authoring device) — every mutation
  /// still gets its own freshly-generated ``Mutation/id``, so each is an
  /// independent, individually idempotent log entry.
  ///
  /// Each descendant's (and the target's own) tombstone is preceded by its
  /// ``ReferenceCascade/mutations(cleaningReferencesTo:kind:in:author:timestamp:)``
  /// cleanup — every live tag membership, `blocks`/`relates-to` link, or
  /// energy reference naming that entity — so a container delete cascades
  /// *two* things at once: DO-19's "every descendant gets tombstoned," and
  /// DO-113's "nothing left behind references a tombstoned entity." Both are
  /// mint-time cascades for the identical reason (the fold triplet stays
  /// tombstone-by-id-only); doing them in one pass here means a deleted
  /// project's own blocks links, and its actions' tag memberships, are
  /// cleaned up in the same batch as the descendants themselves — a caller
  /// never needs to separately think about "but what did the things inside
  /// this container reference."
  public static func mutations(
    deleting node: ContainerNode,
    in state: WorldState,
    author: DeviceID = .local,
    timestamp: Date = currentDate()
  ) -> [Mutation] {
    var mutations: [Mutation] = []
    for descendant in state.liveDescendants(of: node) {
      mutations += ReferenceCascade.mutations(
        cleaningReferencesTo: descendant,
        in: state,
        author: author,
        timestamp: timestamp
      )
      mutations.append(deleteMutation(for: descendant, author: author, timestamp: timestamp))
    }
    mutations += ReferenceCascade.mutations(
      cleaningReferencesTo: node,
      in: state,
      author: author,
      timestamp: timestamp
    )
    mutations.append(deleteMutation(for: node, author: author, timestamp: timestamp))
    return mutations
  }

  private static func deleteMutation(
    for descendant: ContainmentDescendant,
    author: DeviceID,
    timestamp: Date
  ) -> Mutation {
    switch descendant {
    case .action(let id, _): return .deleteAction(id, author: author, timestamp: timestamp)
    case .project(let id, _): return .deleteProject(id, author: author, timestamp: timestamp)
    case .area(let id, _): return .deleteArea(id, author: author, timestamp: timestamp)
    }
  }

  private static func deleteMutation(
    for node: ContainerNode,
    author: DeviceID,
    timestamp: Date
  ) -> Mutation {
    switch node {
    case .project(let id): return .deleteProject(id, author: author, timestamp: timestamp)
    case .area(let id): return .deleteArea(id, author: author, timestamp: timestamp)
    }
  }
}
