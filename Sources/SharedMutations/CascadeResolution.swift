import Foundation
import SharedModels
import SharedUtilities

/// Builds the "Cancel remaining N" bulk-resolve mutations PRD §8.4 pairs with
/// the DO-39 terminal-descendants rejection: "A container cannot move to a
/// terminal status... while it has non-terminal descendants; the user must
/// resolve them first. UX offers a one-tap 'Cancel remaining N' bulk resolve
/// so this is rigorous without being tedious."
///
/// This intentionally diverges from ``CascadeDelete`` (PRD §8.10's own
/// callout): completing/cancelling is a claim about reality, so nothing here
/// tombstones anything — every returned mutation is an ordinary `setFields`
/// status write, moving each live non-terminal descendant to its kind's
/// abandon-terminal category (`cancelled` for an action or project; `retired`
/// for an area — areas have no "cancelled" category, PRD §8.4's "Areas never
/// complete" applies here too). A descendant that is *already* terminal is
/// left untouched — "cancel the remaining," not "re-cancel everything."
public enum CascadeResolution {
  /// The bulk-resolve mutations for every live, non-terminal descendant of
  /// `node` (``SharedMutations/WorldState/liveDescendants(of:)``, filtered to
  /// ``ContainmentDescendant/isTerminal`` `== false`).
  ///
  /// **Batching contract — load-bearing.** This returns *only* the descendant
  /// resolutions, never a mutation for `node` itself: minting node's own
  /// terminal-transition write is the caller's job (it already knows which
  /// terminal category the user chose — Done vs. Cancelled for a project).
  /// The caller **must** push `resolveRemainingMutations(for:in:) +
  /// [thatOwnTransitionMutation]`, **in that order**, through one
  /// ``ServerDatabase/MutationStore/appendBatch(_:)`` call. Order matters
  /// because `appendBatch` validates each mutation against the materialized
  /// state *as of its turn in the batch* (folding accepted entries before
  /// validating the next) — placing every descendant's cancel ahead of node's
  /// own transition is what makes ``MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``
  /// see a fully-resolved subtree by the time it checks node, in the very same
  /// push. Reversing the order (or splitting across two pushes with a push
  /// failure in between) would very likely still leave node's own transition
  /// rejected — the point of doing it in one ordered batch is that the two
  /// halves of "cancel remaining, then complete" can't be observed apart.
  ///
  /// The set this resolves is exactly the set that would block `node`'s
  /// terminal transition — both derive from the identical
  /// ``SharedMutations/WorldState/liveDescendants(of:)`` walk, so resolving
  /// everything this returns is always sufficient (never over- or
  /// under-inclusive) to unblock it.
  public static func resolveRemainingMutations(
    for node: ContainerNode,
    in state: WorldState,
    author: DeviceID = .local,
    timestamp: Date = currentDate()
  ) -> [Mutation] {
    // Deepest-first ordering is load-bearing: cancelling a non-terminal
    // intermediate container is itself a terminal transition, and
    // `appendBatch` validates each entry against state folded from the
    // batch's earlier entries — so every container's descendants must be
    // resolved *before* that container's own cancel appears. The pre-order
    // walk places every ancestor before all of its descendants, and `filter`
    // preserves relative order, so reversing the filtered list yields a
    // valid children-before-parents order.
    state.liveDescendants(of: node).filter { !$0.isTerminal }.reversed().map {
      resolveMutation(for: $0, author: author, timestamp: timestamp)
    }
  }

  private static func resolveMutation(
    for descendant: ContainmentDescendant,
    author: DeviceID,
    timestamp: Date
  ) -> Mutation {
    switch descendant {
    case .action(let id, _):
      return .setActionFields(id, [.status(.cancelled)], author: author, timestamp: timestamp)
    case .project(let id, _):
      return .setProjectFields(
        id,
        [.projectStatus(.cancelled)],
        author: author,
        timestamp: timestamp
      )
    case .area(let id, _):
      return .setAreaFields(id, [.areaStatus(.retired)], author: author, timestamp: timestamp)
    }
  }
}
