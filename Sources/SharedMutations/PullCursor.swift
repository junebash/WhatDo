/// How far through the server-ordered log a client has read.
///
/// Sync is a pull of "everything after what I've already seen": the client sends
/// its cursor, the server streams back mutations with a ``Mutation/sequence``
/// greater than ``lastSequence`` in order, and the client advances the cursor to
/// the highest sequence it received. Because the server total-orders the log,
/// this one integer is a complete, gap-free bookmark (PRD §8.10).
public struct PullCursor: Codable, Sendable, Equatable, Hashable {
  /// The highest server ``Mutation/sequence`` this client has durably applied,
  /// or `nil` if it has never pulled (so the next pull starts from the very
  /// beginning of the log).
  public var lastSequence: Int?

  public init(lastSequence: Int? = nil) { self.lastSequence = lastSequence }

  /// A cursor that has seen nothing; the first pull returns the whole log.
  public static let initial = PullCursor()

  /// Advance the cursor past a freshly-applied, server-ordered mutation.
  ///
  /// Unordered mutations (`sequence == nil`) and mutations at or behind the
  /// cursor leave it unchanged, so applying a batch in any order is safe.
  public mutating func advance(past mutation: Mutation) {
    guard let sequence = mutation.sequence else { return }
    if sequence > (lastSequence ?? Int.min) { lastSequence = sequence }
  }
}
