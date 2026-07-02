import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// The kind of change a ``Mutation`` carries — an append-only, replayable op.
///
/// The slice's three op kinds (PRD §8.11): create an action, set one or more
/// fields, or delete (tombstone). `create` carries the full initial
/// ``SharedModels/Action`` snapshot so replay can insert it in one step; later
/// `setFields` writes override individual fields by last-writer-wins.
public enum Operation: Codable, Sendable, Equatable {
  /// Create an action with its initial snapshot. Only valid for
  /// ``EntityKind/action``.
  case createAction(Action)

  /// Write one or more fields (per-field LWW). The entity is created implicitly
  /// on first write for kinds without a `create` op (e.g. the coefficient
  /// config).
  case setFields([FieldChange])

  /// Tombstone the entity. Terminal: a tombstoned entity ignores all later
  /// writes and cannot be recreated (PRD §8.10, soft-delete via tombstones).
  case delete
}

/// One entry in the append-only mutation log — the unit of sync (PRD §8.10).
///
/// A mutation is minted **offline** against a client-generated entity UUID,
/// stamped with the author device and a client wall-clock `timestamp`, and left
/// with a `nil` ``sequence`` until the server totally-orders it. It is a pure
/// value type — `Codable` for the wire, `Sendable` for concurrent sync — so the
/// identical shape crosses the boundary and replays on either side.
///
/// See the module doc for the per-field last-writer-wins ordering these
/// envelopes participate in.
public struct Mutation: Codable, Sendable, Equatable, Identifiable {
  /// Stable, client-generated identifier for this log entry, assigned offline.
  /// Distinct from the *entity* it targets (``entityID``): one entity accretes
  /// many mutations, each with its own id. Also the idempotency key — the server
  /// can dedupe a re-sent mutation by id.
  public var id: SharedUtilities.ID<Mutation>

  /// The raw UUID of the entity this mutation targets, scoped by ``entityKind``.
  /// Stored untyped because the log is heterogeneous; helpers reconstruct the
  /// phantom-typed id (e.g. `ID<Action>`) when materializing.
  public var entityID: UUID

  /// Which kind of entity ``entityID`` names.
  public var entityKind: EntityKind

  /// The author — the device/user that minted the mutation. Always
  /// ``DeviceID/local`` in the single-user v0.5 (PRD §8.10).
  public var author: DeviceID

  /// The client wall-clock instant the mutation was created. Every field the
  /// mutation writes is stamped with this instant; it is the field-timestamp
  /// tiebreak in last-writer-wins.
  public var timestamp: Date

  /// The change itself.
  public var operation: Operation

  /// The server-assigned position in the total order, or `nil` until the server
  /// has ordered this mutation. Unique and monotonically increasing across the
  /// log; the primary key for last-writer-wins and for the ``PullCursor``.
  public var sequence: Int?

  public init(
    id: SharedUtilities.ID<Mutation> = .generate(), entityID: UUID, entityKind: EntityKind,
    author: DeviceID = .local, timestamp: Date = currentDate(), operation: Operation,
    sequence: Int? = nil
  ) {
    self.id = id
    self.entityID = entityID
    self.entityKind = entityKind
    self.author = author
    self.timestamp = timestamp
    self.operation = operation
    self.sequence = sequence
  }
}

extension Mutation {
  /// The human-readable title this mutation sets on its target, when it carries
  /// one: the snapshot title of a `createAction`, or a `setFields` title write.
  /// `nil` for ops that don't name a title (a bare `delete`, a non-title field
  /// write, a coefficient change) — callers fall back to the entity id.
  ///
  /// Used to name the affected item in a user-facing rollback message: the
  /// reject path carries only mutation ids, so the client reads the title back
  /// off the pushed mutation it must undo.
  public var targetTitle: String? {
    switch operation {
    case .createAction(let action): return action.title
    case .setFields(let changes):
      for case .title(let title) in changes { return title }
      return nil
    case .delete: return nil
    }
  }
}

extension Mutation {
  /// Mint a create-action mutation. `entityID`/`entityKind` are derived from the
  /// snapshot so the envelope and payload can't disagree.
  public static func create(
    _ action: Action, id: SharedUtilities.ID<Mutation> = .generate(), author: DeviceID = .local,
    timestamp: Date = currentDate(), sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id, entityID: action.id.rawValue, entityKind: .action, author: author,
      timestamp: timestamp, operation: .createAction(action), sequence: sequence)
  }

  /// Mint a set-fields mutation targeting an action.
  public static func setActionFields(
    _ actionID: SharedUtilities.ID<Action>, _ changes: [FieldChange],
    id: SharedUtilities.ID<Mutation> = .generate(), author: DeviceID = .local,
    timestamp: Date = currentDate(), sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id, entityID: actionID.rawValue, entityKind: .action, author: author,
      timestamp: timestamp, operation: .setFields(changes), sequence: sequence)
  }

  /// Mint a delete (tombstone) mutation targeting an action.
  public static func deleteAction(
    _ actionID: SharedUtilities.ID<Action>, id: SharedUtilities.ID<Mutation> = .generate(),
    author: DeviceID = .local, timestamp: Date = currentDate(), sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id, entityID: actionID.rawValue, entityKind: .action, author: author,
      timestamp: timestamp, operation: .delete, sequence: sequence)
  }

  /// Mint a set-coefficient mutation targeting the single coefficient-config
  /// entity (``CoefficientConfig/entityID``).
  public static func setCoefficient(
    _ priority: Priority, to value: Double, id: SharedUtilities.ID<Mutation> = .generate(),
    author: DeviceID = .local, timestamp: Date = currentDate(), sequence: Int? = nil
  ) -> Mutation {
    Mutation(
      id: id, entityID: CoefficientConfig.entityID, entityKind: .coefficientConfig, author: author,
      timestamp: timestamp, operation: .setFields([.coefficient(priority, value)]),
      sequence: sequence)
  }
}
