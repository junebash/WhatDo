import Foundation
import Logging
import PostgresNIO
import SharedModels
import SharedMutations
import SharedUtilities
import Tagged

/// The Postgres-backed ``MutationStore``.
///
/// Wraps a running `PostgresClient` (see ``PostgresDatabase/withClient(configuration:logger:_:)``).
/// The append-only log lives in `mutation_log`; the current per-field state of
/// every action is folded into the materialized `actions` table. Each
/// ``append(_:)`` writes the log row and updates the projection inside one
/// transaction, so the two never drift.
///
/// Payloads round-trip through ``JSONEncoder/whatDo``/``JSONDecoder/whatDo`` so a
/// stored mutation decodes back byte-for-byte (dates included) regardless of how
/// Postgres normalizes the `jsonb`.
public struct PostgresMutationStore: MutationStore {
  let client: PostgresClient
  let logger: Logger

  public init(client: PostgresClient, logger: Logger) {
    self.client = client
    self.logger = logger
  }

  @discardableResult public func append(_ mutation: Mutation) async throws -> Mutation {
    try await client.withTransaction(logger: logger) { connection in
      try await Self.lockLog(on: connection, logger: logger)
      return try await Self.appendOne(mutation, on: connection, logger: logger)
    }
  }

  @discardableResult public func appendBatch(_ mutations: [Mutation]) async throws -> [Mutation] {
    guard !mutations.isEmpty else { return [] }
    return try await client.withTransaction(logger: logger) { connection in
      // One ordered transaction for the whole push (PRD §8.10, JB-258): the
      // advisory lock serializes concurrent appenders so BIGSERIAL sequence
      // assignment and materialization stay in lock-step, and the batch's
      // mutations get a contiguous, totally-ordered block of sequences.
      try await Self.lockLog(on: connection, logger: logger)
      var ordered: [Mutation] = []
      ordered.reserveCapacity(mutations.count)
      for mutation in mutations {
        ordered.append(try await Self.appendOne(mutation, on: connection, logger: logger))
      }
      return ordered
    }
  }

  /// Serialize the append path across connections for the duration of the
  /// transaction. Materialization applies straight column writes assuming inputs
  /// arrive in server-sequence order; holding this lock guarantees that two
  /// concurrent pushes can't interleave their `INSERT … RETURNING sequence` and
  /// their `UPDATE`s such that an older sequence overwrites a newer one.
  private static func lockLog(on connection: PostgresConnection, logger: Logger) async throws {
    // A fixed, arbitrary key namespacing the single append lock.
    _ = try await connection.query("SELECT pg_advisory_xact_lock(0x7768_6174)", logger: logger)
  }

  /// Insert one log row (letting BIGSERIAL assign the total-order sequence) and
  /// fold it into the materialized state. Re-appending the same mutation id is a
  /// no-op that still returns the sequence already assigned (idempotent push
  /// retries, PRD §8.10): the log's `mutation_id` is the idempotency key, so a
  /// re-push never gets a second sequence. Re-folding is harmless because every
  /// op carries an *absolute* value (set title to X, tombstone), so materializing
  /// twice lands the same state — the definition of not double-applying here.
  /// Must run inside ``lockLog(on:logger:)``.
  private static func appendOne(
    _ mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> Mutation {
    let payload = try encodePayload(mutation)
    let rows = try await connection.query(
      """
      INSERT INTO mutation_log
        (mutation_id, entity_id, entity_kind, author_id, client_timestamp, payload)
      VALUES
        (\(mutation.id.rawValue), \(mutation.entityID), \(mutation.entityKind.rawValue),
         \(mutation.author.rawValue), \(mutation.timestamp), \(payload)::jsonb)
      ON CONFLICT (mutation_id) DO UPDATE SET mutation_id = mutation_log.mutation_id
      RETURNING sequence
      """, logger: logger)

    var sequence: Int64?
    for try await row in rows { sequence = try row.decode(Int64.self) }
    guard let sequence else { throw MutationStoreError.sequenceNotReturned }

    try await materialize(mutation, on: connection, logger: logger)

    var ordered = mutation
    ordered.sequence = Int(sequence)
    return ordered
  }

  public func mutations(since cursor: PullCursor) async throws -> [Mutation] {
    let after = Int64(cursor.lastSequence ?? 0)
    let rows = try await client.query(
      """
      SELECT sequence, payload::text FROM mutation_log
      WHERE sequence > \(after)
      ORDER BY sequence ASC
      LIMIT \(Int64(mutationPullPageSize))
      """, logger: logger)

    var result: [Mutation] = []
    for try await row in rows {
      let (sequence, payload) = try row.decode((Int64, String).self)
      result.append(try Self.decodePayload(payload, sequence: sequence))
    }
    return result
  }

  public func materializedActions() async throws -> [Action] {
    let rows = try await client.query(
      """
      SELECT id, title, status, priority, parent::text, due_date, defer_date, planned_date, created_at
      FROM actions
      WHERE tombstoned = false
      ORDER BY created_at ASC, id ASC
      """, logger: logger)

    var result: [Action] = []
    for try await row in rows { result.append(try Self.decodeAction(row)) }
    return result
  }

  public func materializedAction(id: ID<Action>) async throws -> Action? {
    let rows = try await client.query(
      """
      SELECT id, title, status, priority, parent::text, due_date, defer_date, planned_date, created_at
      FROM actions
      WHERE id = \(id.rawValue) AND tombstoned = false
      """, logger: logger)

    for try await row in rows { return try Self.decodeAction(row) }
    return nil
  }
}

// MARK: - Materialization

extension PostgresMutationStore {
  /// Fold one mutation into the materialized `actions` table. Applied in the same
  /// transaction as the log insert, in server-sequence order, so a straight
  /// column write is correct per-field last-writer-wins.
  static func materialize(_ mutation: Mutation, on connection: PostgresConnection, logger: Logger)
    async throws
  {
    switch mutation.operation {
    case .createAction(let action):
      guard mutation.entityKind == .action else { return }
      try await upsertAction(action, on: connection, logger: logger)

    case .setFields(let changes):
      guard mutation.entityKind == .action else { return }
      let actionID = mutation.entityID
      for change in changes {
        try await apply(change, actionID: actionID, on: connection, logger: logger)
      }

    case .delete:
      guard mutation.entityKind == .action else { return }
      try await connection.query(
        "UPDATE actions SET tombstoned = true WHERE id = \(mutation.entityID)", logger: logger)
    }
  }

  private static func upsertAction(
    _ action: Action, on connection: PostgresConnection, logger: Logger
  ) async throws {
    let parent = try encodeParent(action.parent)
    // A tombstone is terminal: an already-deleted row ignores a re-create.
    try await connection.query(
      """
      INSERT INTO actions
        (id, title, status, priority, parent, due_date, defer_date, planned_date, created_at,
         tombstoned)
      VALUES
        (\(action.id.rawValue), \(action.title), \(action.status.rawValue),
         \(action.priority.rawValue), \(parent)::jsonb, \(action.dueDate), \(action.deferDate),
         \(action.plannedDate), \(action.createdAt), false)
      ON CONFLICT (id) DO UPDATE SET
        title = EXCLUDED.title, status = EXCLUDED.status, priority = EXCLUDED.priority,
        parent = EXCLUDED.parent, due_date = EXCLUDED.due_date, defer_date = EXCLUDED.defer_date,
        planned_date = EXCLUDED.planned_date, created_at = EXCLUDED.created_at
      WHERE actions.tombstoned = false
      """, logger: logger)
  }

  /// Apply one field write to the materialized row. Writes never touch a
  /// tombstoned row, and a write to an action that has not been created yet is a
  /// no-op (the `WHERE id` matches nothing) — mirroring ``SharedMutations/WorldState``.
  private static func apply(
    _ change: FieldChange, actionID: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws {
    switch change {
    case .title(let value):
      try await connection.query(
        "UPDATE actions SET title = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger)
    case .status(let value):
      try await connection.query(
        "UPDATE actions SET status = \(value.rawValue) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger)
    case .priority(let value):
      try await connection.query(
        """
        UPDATE actions SET priority = \(value.rawValue)
        WHERE id = \(actionID) AND tombstoned = false
        """, logger: logger)
    case .parent(let value):
      let parent = try encodeParent(value)
      try await connection.query(
        "UPDATE actions SET parent = \(parent)::jsonb WHERE id = \(actionID) AND tombstoned = false",
        logger: logger)
    case .dueDate(let value):
      try await connection.query(
        "UPDATE actions SET due_date = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger)
    case .deferDate(let value):
      try await connection.query(
        "UPDATE actions SET defer_date = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger)
    case .plannedDate(let value):
      try await connection.query(
        "UPDATE actions SET planned_date = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger)
    case .coefficient:
      // The coefficient config is not materialized into `actions`; it stays in
      // the log and is replayed by readers that need it (out of JB-256 scope).
      return
    }
  }
}

// MARK: - Encoding

extension PostgresMutationStore {
  static func encodePayload(_ mutation: Mutation) throws -> String {
    // The `sequence` column is authoritative; never persist it inside the
    // payload so a stored mutation can't disagree with its own ordering.
    var stored = mutation
    stored.sequence = nil
    let data = try JSONEncoder.whatDo.encode(stored)
    return String(decoding: data, as: UTF8.self)
  }

  static func decodePayload(_ json: String, sequence: Int64) throws -> Mutation {
    var mutation: Mutation
    do { mutation = try JSONDecoder.whatDo.decode(Mutation.self, from: Data(json.utf8)) } catch {
      throw MutationStoreError.corruptRow("mutation payload at sequence \(sequence): \(error)")
    }
    mutation.sequence = Int(sequence)
    return mutation
  }

  static func encodeParent(_ parent: ActionParent?) throws -> String? {
    guard let parent else { return nil }
    let data = try JSONEncoder.whatDo.encode(parent)
    return String(decoding: data, as: UTF8.self)
  }

  static func decodeParent(_ json: String?) throws -> ActionParent? {
    guard let json, !json.isEmpty else { return nil }
    do { return try JSONDecoder.whatDo.decode(ActionParent.self, from: Data(json.utf8)) } catch {
      throw MutationStoreError.corruptRow("action parent: \(error)")
    }
  }

  static func decodeAction(_ row: PostgresRow) throws -> Action {
    let (id, title, status, priority, parent, dueDate, deferDate, plannedDate, createdAt) =
      try row.decode((UUID, String, String, String, String?, Date?, Date?, Date?, Date).self)

    guard let statusCategory = ActionStatusCategory(rawValue: status) else {
      throw MutationStoreError.corruptRow("unknown action status '\(status)'")
    }
    guard let priorityLevel = Priority(rawValue: priority) else {
      throw MutationStoreError.corruptRow("unknown action priority '\(priority)'")
    }

    return Action(
      id: ID<Action>(rawValue: id), title: title, status: statusCategory, priority: priorityLevel,
      parent: try decodeParent(parent), dueDate: dueDate, deferDate: deferDate,
      plannedDate: plannedDate, createdAt: createdAt)
  }
}
