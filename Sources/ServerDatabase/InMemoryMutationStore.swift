import Foundation
import SharedModels
import SharedMutations
import SharedUtilities

/// An in-memory ``MutationStore`` for tests and previews.
///
/// Keeps the append-only log in an array and assigns sequences from a counter,
/// mirroring the server's total order. Materialized reads simply replay the log
/// through ``SharedMutations/WorldState``, so this store is by construction
/// consistent with the reference materializer the whole system agrees on.
public actor InMemoryMutationStore: MutationStore {
  private var log: [Mutation] = []
  private var nextSequence: Int

  public init(startingSequence: Int = 1) { self.nextSequence = startingSequence }

  @discardableResult public func append(_ mutation: Mutation) async throws -> Mutation {
    orderAndAppend(mutation)
  }

  @discardableResult public func appendBatch(_ mutations: [Mutation]) async throws -> [Mutation] {
    // No `await` inside the loop, so the actor runs the whole batch without
    // interleaving another task's append — the in-memory analogue of the
    // server's single ordered transaction.
    mutations.map(orderAndAppend)
  }

  /// Assign the next sequence and append, or return the already-ordered entry if
  /// this id is already in the log (idempotency key is the mutation id).
  private func orderAndAppend(_ mutation: Mutation) -> Mutation {
    if let existing = log.first(where: { $0.id == mutation.id }) { return existing }
    var ordered = mutation
    ordered.sequence = nextSequence
    nextSequence += 1
    log.append(ordered)
    return ordered
  }

  public func mutations(since cursor: PullCursor) async throws -> [Mutation] {
    let after = cursor.lastSequence ?? Int.min
    return
      log
      .filter { ($0.sequence ?? Int.min) > after }
      .sorted { ($0.sequence ?? Int.min) < ($1.sequence ?? Int.min) }
      .prefix(mutationPullPageSize)
      .map { $0 }
  }

  public func materializedActions() async throws -> [Action] {
    WorldState.materialize(log).liveActions
  }

  public func materializedAction(id: ID<Action>) async throws -> Action? {
    WorldState.materialize(log).actions[id]
  }
}
