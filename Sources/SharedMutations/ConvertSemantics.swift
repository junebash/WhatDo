/// The result of deciding an Action ↔ Project conversion: either the fold
/// skips the mutation entirely, or it moves the mapped snapshot into the
/// destination kind.
public enum ConvertOutcome<Destination>: Sendable where Destination: Sendable {
  case skip
  case convert(Destination)
}

/// The one convert rule (PRD §8.4) every fold applies, in both directions —
/// extracted so ``WorldState``, the client SQLite fold, and the server
/// Postgres fold cannot drift:
///
/// - A convert whose **source is not live** (missing or tombstoned — callers
///   pass an already-liveness-filtered snapshot) is skipped. Validation
///   rejects it upstream; the folds degrade to a no-op on a broken log.
/// - A **tombstone in the destination kind is terminal** as everywhere else:
///   converting into it is skipped and the entity stays in its current kind.
/// - Otherwise the entity converts: the caller **removes the source outright**
///   (never tombstones it — the entity moved kinds, it did not die, so a later
///   convert back can re-materialize it) and upserts `mapping(source)` under
///   the identical UUID.
///
/// Pure by design: each fold gathers the two inputs with its own I/O, then
/// executes the outcome — so the same function serves the in-memory,
/// synchronous-SQL, and async-SQL folds alike. Because the decision is made
/// before any effect runs, the destination-tombstone check always precedes
/// the source removal.
public func convertOutcome<Source, Destination>(
  source: Source?,
  destinationTombstoned: Bool,
  mapping: (Source) -> Destination
) -> ConvertOutcome<Destination> {
  guard let source, !destinationTombstoned else { return .skip }
  return .convert(mapping(source))
}
