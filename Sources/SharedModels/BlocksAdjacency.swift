/// Adjacency queries over a collection of ``BlocksLink`` rows — built here
/// (DO-51) so its two wave-3 consumers, the blocking urgency term (DO-46) and
/// the availability predicate (DO-42), each get the one direction they need
/// without touching this file or ``BlocksLink`` themselves: DO-46 wants
/// "what does this entity block" (``blocking(from:)``) to raise an entity's
/// urgency by whatever it's holding up; DO-42 wants "what blocks this entity"
/// (``blockedBy(_:)``) to decide whether an entity is available yet.
///
/// Lives in `SharedModels` — not `SharedMutations`'s `WorldState` — because
/// ``UrgencyEngine`` (home to DO-46's term) depends only on `SharedModels`,
/// not `SharedMutations`; a helper defined against ``WorldState`` would be
/// unreachable from there. It operates on any `Collection<BlocksLink>` (a
/// materialized `[BlocksLink]` a caller has already fetched, filtered to live
/// rows), so it carries no query/persistence concerns of its own — same
/// reasoning as ``SharedModels/Project/init(converting:)``, a pure derivation
/// with no I/O.
///
/// **Not** cycle detection: these are one-hop, direct-neighbor lookups only.
/// Walking the transitive closure (and detecting a cycle in it) is DO-87,
/// deliberately a separate, later ticket — see ``BlocksLink``'s doc comment.
extension Collection where Element == BlocksLink {
  /// The endpoints `entity` directly blocks — the outgoing edges where
  /// `entity` is the blocker (``BlocksLink/from``).
  public func blocking(from entity: BlocksEndpoint) -> [BlocksEndpoint] {
    filter { $0.from == entity }.map(\.to)
  }

  /// The endpoints that directly block `entity` — the incoming edges where
  /// `entity` is the blocked side (``BlocksLink/to``).
  public func blockedBy(_ entity: BlocksEndpoint) -> [BlocksEndpoint] {
    filter { $0.to == entity }.map(\.from)
  }
}
