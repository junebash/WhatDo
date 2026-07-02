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
      switch try await Self.appendOne(mutation, on: connection, logger: logger) {
      case .accepted(let ordered): return ordered
      case .rejected(let rejection): throw MutationStoreError.rejected(rejection.reason)
      }
    }
  }

  @discardableResult public func appendBatch(_ mutations: [Mutation]) async throws
    -> BatchAppendResult
  {
    guard !mutations.isEmpty else { return BatchAppendResult(accepted: [], rejected: []) }
    return try await client.withTransaction(logger: logger) { connection in
      // One ordered transaction for the whole push (PRD §8.10, JB-258): the
      // advisory lock serializes concurrent appenders so BIGSERIAL sequence
      // assignment and materialization stay in lock-step, and the batch's
      // accepted mutations get a contiguous, totally-ordered block of sequences.
      // A per-mutation reject (JB-260) skips both the insert and the
      // materialization write, so it can't corrupt the projection.
      try await Self.lockLog(on: connection, logger: logger)
      var accepted: [Mutation] = []
      var rejected: [RejectedAppend] = []
      accepted.reserveCapacity(mutations.count)
      for mutation in mutations {
        switch try await Self.appendOne(mutation, on: connection, logger: logger) {
        case .accepted(let ordered): accepted.append(ordered)
        case .rejected(let rejection): rejected.append(rejection)
        }
      }
      return BatchAppendResult(accepted: accepted, rejected: rejected)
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

  /// The outcome of appending one mutation: ordered (and materialized), or
  /// refused per ``SharedMutations/MutationValidation`` (JB-260).
  private enum AppendOutcome {
    case accepted(Mutation)
    case rejected(RejectedAppend)
  }

  /// Look up whether `mutationID` is already in the log (the idempotency key,
  /// PRD §8.10) and, if so, its assigned sequence.
  private static func existingSequence(
    for mutationID: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws -> Int64? {
    let rows = try await connection.query(
      "SELECT sequence FROM mutation_log WHERE mutation_id = \(mutationID)", logger: logger)
    for try await row in rows { return try row.decode(Int64.self) }
    return nil
  }

  /// The materialized status of the entity `mutation` targets, per the
  /// `actions` projection (JB-260). The coefficient config has no create/delete
  /// lifecycle, so it is always `.live`.
  private static func targetStatus(
    for mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> EntityStatus {
    guard mutation.entityKind == .action else { return .live }
    let rows = try await connection.query(
      "SELECT tombstoned FROM actions WHERE id = \(mutation.entityID)", logger: logger)
    for try await row in rows { return try row.decode(Bool.self) ? .tombstoned : .live }
    return .unknown
  }

  /// Insert one log row (letting BIGSERIAL assign the total-order sequence) and
  /// fold it into the materialized state — or reject it (JB-260) without
  /// touching either.
  ///
  /// Re-appending the same mutation id is a no-op that still returns the
  /// sequence already assigned (idempotent push retries, PRD §8.10): the log's
  /// `mutation_id` is the idempotency key, so a re-push never gets a second
  /// sequence, is never re-validated, and is never re-materialized — an
  /// idempotent retry can't be rejected by a status change its own first
  /// application caused (e.g. a retried delete after the entity it just
  /// tombstoned). Must run inside ``lockLog(on:logger:)``.
  private static func appendOne(
    _ mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> AppendOutcome {
    if let sequence = try await existingSequence(
      for: mutation.id.rawValue, on: connection, logger: logger)
    {
      var ordered = mutation
      ordered.sequence = Int(sequence)
      return .accepted(ordered)
    }

    let status = try await targetStatus(for: mutation, on: connection, logger: logger)
    if let reason = MutationValidation.reject(mutation, targetStatus: status) {
      return .rejected(RejectedAppend(id: mutation.id, reason: reason))
    }

    let payload = try encodePayload(mutation)
    let rows = try await connection.query(
      """
      INSERT INTO mutation_log
        (mutation_id, entity_id, entity_kind, author_id, client_timestamp, payload)
      VALUES
        (\(mutation.id.rawValue), \(mutation.entityID), \(mutation.entityKind.rawValue),
         \(mutation.author.rawValue), \(mutation.timestamp), \(payload)::jsonb)
      RETURNING sequence
      """, logger: logger)

    var sequence: Int64?
    for try await row in rows { sequence = try row.decode(Int64.self) }
    guard let sequence else { throw MutationStoreError.sequenceNotReturned }

    try await materialize(mutation, on: connection, logger: logger)

    var ordered = mutation
    ordered.sequence = Int(sequence)
    return .accepted(ordered)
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
  ///
  /// Routes exactly as the reference fold does (see the extension recipe on
  /// ``SharedMutations/Operation``): create is per-kind at the op level, delete
  /// routes on ``SharedMutations/Mutation/entityKind``, and each field routes on
  /// its ``SharedMutations/FieldChange`` case — so a new entity kind is a
  /// copy-and-adapt of the `Action` seams below, not a rewrite.
  static func materialize(_ mutation: Mutation, on connection: PostgresConnection, logger: Logger)
    async throws
  {
    switch mutation.operation {
    case .createAction(let action):
      guard mutation.entityKind == .action else { return }
      try await upsertAction(action, on: connection, logger: logger)

    case .createProject, .createArea:
      // Project/area server tables land in a later P5 issue; until then their
      // create ops are not materialized. The mutation still lives in the log and
      // replays once the schema exists.
      return

    case .setFields(let changes):
      for change in changes {
        try await apply(
          change, entityID: mutation.entityID, kind: mutation.entityKind, on: connection,
          logger: logger)
      }

    case .delete:
      try await applyDelete(
        entityID: mutation.entityID, kind: mutation.entityKind, on: connection, logger: logger)
    }
  }

  /// Route a tombstone to the projection for its ``EntityKind``. One arm per
  /// kind: a new kind adds a case here (the compiler flags the gap), leaving
  /// `action` untouched.
  private static func applyDelete(
    entityID: UUID, kind: EntityKind, on connection: PostgresConnection, logger: Logger
  ) async throws {
    switch kind {
    case .action:
      try await connection.query(
        "UPDATE actions SET tombstoned = true WHERE id = \(entityID)", logger: logger)

    case .project, .area:
      // Project/area server tables land in a later P5 issue; nothing to
      // tombstone yet.
      break

    case .coefficientConfig:
      // The coefficient config has no create/delete lifecycle; nothing to
      // tombstone. (Validation rejects such a delete as malformed upstream.)
      break
    }
  }

  /// Route one field write to the projection that owns its field. Each
  /// ``SharedMutations/FieldChange`` case names a single entity kind, so a new
  /// kind's fields add arms here that delegate to a new `apply…Field` sibling.
  private static func apply(
    _ change: FieldChange, entityID: UUID, kind: EntityKind, on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch change {
    case .coefficient:
      // The coefficient config is not materialized into `actions`; it stays in
      // the log and is replayed by readers that need it (out of JB-256 scope).
      return

    case .title, .status, .priority, .parent, .dueDate, .deferDate, .plannedDate:
      guard kind == .action else { return }
      try await applyActionField(change, actionID: entityID, on: connection, logger: logger)

    case .projectTitle, .projectStatus, .projectParent, .projectDueDate, .projectDeferDate,
      .projectPlannedDate, .areaTitle, .areaStatus, .areaParent:
      // Project/area server projections land in a later P5 issue; the write
      // stays in the log and replays once those tables exist.
      return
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

  /// Apply one action-field write to the materialized row. Writes never touch a
  /// tombstoned row, and a write to an action that has not been created yet is a
  /// no-op (the `WHERE id` matches nothing) — mirroring ``SharedMutations/WorldState``.
  private static func applyActionField(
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
    case .coefficient, .projectTitle, .projectStatus, .projectParent, .projectDueDate,
      .projectDeferDate, .projectPlannedDate, .areaTitle, .areaStatus, .areaParent:
      // Unreachable: the router (`apply(_:entityID:kind:…)`) intercepts these
      // non-action writes before they reach the action projection. Present for
      // exhaustiveness only.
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
