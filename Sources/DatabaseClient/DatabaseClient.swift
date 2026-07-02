import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities

/// The client's local store, as a `swift-dependencies` dependency (PRD §8.10).
///
/// ``DatabaseClient`` is the write side of the local-first store: it folds
/// mutations into the materialized tables and maintains the outbox and pull
/// cursor. The read side is the SQLite database itself — the list UI observes
/// ``ActionRecord``/``CoefficientRecord`` reactively with `@FetchAll`/`@FetchOne`
/// against ``Dependencies/DependencyValues/defaultDatabase``, so reads need no
/// indirection through this type.
///
/// Every operation resolves the database from `defaultDatabase` at call time, so
/// the same client runs against an on-disk store in the app and an in-memory
/// store under tests and previews — the "live vs in-memory" split is realized by
/// ``Dependencies/DependencyValues/bootstrapDatabase()``, not by two separate
/// client implementations.
public struct DatabaseClient: Sendable {
  /// Apply a locally-minted mutation optimistically: fold it into the
  /// materialized tables **and** enqueue it in the outbox, atomically, so an
  /// offline write shows up in the UI immediately and is queued for the next push.
  public var enqueue: @Sendable (_ mutation: Mutation) throws -> Void

  /// Apply a batch of server-ordered mutations pulled from the log: fold each into
  /// the materialized tables, drop any that the outbox was still holding (now
  /// acknowledged), and advance the pull cursor — all atomically.
  public var applyServerMutations: @Sendable (_ mutations: [Mutation]) throws -> Void

  /// Remove acknowledged mutations from the outbox by id.
  public var acknowledge: @Sendable (_ ids: [ID<Mutation>]) throws -> Void

  /// Rebuild the whole materialized projection from authoritative server state,
  /// discarding any optimistic effect the server did not accept — the rollback
  /// primitive (PRD §8.10). Given `serverLog`, the full server-ordered log from
  /// the beginning, this atomically clears the materialized tables, folds the
  /// authoritative log, re-folds whatever is still pending in the outbox on top
  /// (so surviving optimistic writes are preserved), and sets the pull cursor.
  /// Callers first drop the rejected mutation(s) from the outbox via
  /// ``acknowledge(_:)`` so the rejected effect does not get re-folded.
  public var rebuildFromServerLog:
    @Sendable (_ serverLog: [Mutation], _ cursor: PullCursor) throws -> Void

  /// The not-yet-acknowledged mutations, in FIFO push order.
  public var pendingMutations: @Sendable () throws -> [Mutation]

  /// The current pull cursor (``PullCursor/initial`` if never pulled).
  public var pullCursor: @Sendable () throws -> PullCursor

  /// Persist the pull cursor.
  public var setPullCursor: @Sendable (_ cursor: PullCursor) throws -> Void

  public init(
    enqueue: @escaping @Sendable (Mutation) throws -> Void,
    applyServerMutations: @escaping @Sendable ([Mutation]) throws -> Void,
    acknowledge: @escaping @Sendable ([ID<Mutation>]) throws -> Void,
    rebuildFromServerLog: @escaping @Sendable ([Mutation], PullCursor) throws -> Void,
    pendingMutations: @escaping @Sendable () throws -> [Mutation],
    pullCursor: @escaping @Sendable () throws -> PullCursor,
    setPullCursor: @escaping @Sendable (PullCursor) throws -> Void
  ) {
    self.enqueue = enqueue
    self.applyServerMutations = applyServerMutations
    self.acknowledge = acknowledge
    self.rebuildFromServerLog = rebuildFromServerLog
    self.pendingMutations = pendingMutations
    self.pullCursor = pullCursor
    self.setPullCursor = setPullCursor
  }
}

// MARK: - Live implementation

extension DatabaseClient {
  /// The real client. All operations resolve ``defaultDatabase`` at call time and
  /// run inside a single write transaction where they mutate state, so the
  /// materialized tables, outbox, and cursor never drift.
  public static let live = DatabaseClient(
    enqueue: { mutation in
      @Dependency(\.defaultDatabase) var database
      try database.write { db in
        try materialize(mutation, into: db)
        try OutboxRecord.upsert { OutboxRecord(mutation) }.execute(db)
      }
    },
    applyServerMutations: { mutations in
      @Dependency(\.defaultDatabase) var database
      try database.write { db in
        var cursor = try readCursor(db)
        for mutation in mutations {
          try materialize(mutation, into: db)
          try OutboxRecord.where { $0.id.eq(mutation.id.rawValue) }.delete().execute(db)
          cursor.advance(past: mutation)
        }
        try writeCursor(cursor, into: db)
      }
    },
    acknowledge: { ids in
      @Dependency(\.defaultDatabase) var database
      let rawIDs = ids.map(\.rawValue)
      try database.write { db in try OutboxRecord.where { $0.id.in(rawIDs) }.delete().execute(db) }
    },
    rebuildFromServerLog: { serverLog, cursor in
      @Dependency(\.defaultDatabase) var database
      try database.write { db in
        // Drop the whole materialized projection so no optimistic effect the
        // server rejected can survive as a stale row.
        try ActionRecord.delete().execute(db)
        try CoefficientRecord.delete().execute(db)
        // Fold the authoritative log, then re-fold the still-pending outbox on
        // top so un-acknowledged optimistic writes are preserved.
        for mutation in serverLog { try materialize(mutation, into: db) }
        for record in try OutboxRecord.pending.fetchAll(db) {
          try materialize(record.mutation, into: db)
        }
        try writeCursor(cursor, into: db)
      }
    },
    pendingMutations: {
      @Dependency(\.defaultDatabase) var database
      return try database.read { db in try OutboxRecord.pending.fetchAll(db).map(\.mutation) }
    },
    pullCursor: {
      @Dependency(\.defaultDatabase) var database
      return try database.read { db in try readCursor(db) }
    },
    setPullCursor: { cursor in
      @Dependency(\.defaultDatabase) var database
      try database.write { db in try writeCursor(cursor, into: db) }
    })
}

// MARK: - Materialization

extension DatabaseClient {
  /// Fold one mutation into the materialized tables, mirroring
  /// ``SharedMutations/WorldState/apply(_:)`` and the server's Postgres
  /// materializer. Applied inside the caller's write transaction.
  ///
  /// Routes exactly as the reference fold does (see the extension recipe on
  /// ``SharedMutations/Operation``): create is per-kind at the op level, delete
  /// routes on ``SharedMutations/Mutation/entityKind``, and each field routes on
  /// its ``SharedMutations/FieldChange`` case — so a new entity kind is a
  /// copy-and-adapt of the `Action` seams below, not a rewrite.
  static func materialize(_ mutation: Mutation, into db: Database) throws {
    switch mutation.operation {
    case .createAction(let action):
      guard mutation.entityKind == .action else { return }
      try createAction(action, into: db)

    case .createProject, .createArea:
      // Project/area client tables land in a later P5 issue; until then their
      // create ops are ignored on the client. The mutation still lives in the
      // log and replays once the schema exists.
      return

    case .setFields(let changes):
      for change in changes {
        try apply(change, entityID: mutation.entityID, kind: mutation.entityKind, into: db)
      }

    case .delete: try applyDelete(entityID: mutation.entityID, kind: mutation.entityKind, into: db)
    }
  }

  /// Route a tombstone to the table for its ``EntityKind``. One arm per kind: a
  /// new kind adds a case here (the compiler flags the gap), leaving `action`
  /// untouched.
  private static func applyDelete(entityID: UUID, kind: EntityKind, into db: Database) throws {
    switch kind {
    case .action:
      try ActionRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(db)

    case .project, .area:
      // Project/area client tables land in a later P5 issue; nothing to
      // tombstone yet.
      break

    case .coefficientConfig:
      // The coefficient config has no create/delete lifecycle; nothing to
      // tombstone. (Validation rejects such a delete as malformed upstream.)
      break
    }
  }

  /// Route one field write to the table that owns its field. Each
  /// ``SharedMutations/FieldChange`` case names a single entity kind, so a new
  /// kind's fields add arms here that delegate to a new `apply…Field` sibling.
  private static func apply(
    _ change: FieldChange, entityID: UUID, kind: EntityKind, into db: Database
  ) throws {
    switch change {
    case .coefficient(let priority, let value):
      try CoefficientRecord.upsert { CoefficientRecord(priority: priority, value: value) }.execute(
        db)

    case .title, .status, .priority, .parent, .dueDate, .deferDate, .plannedDate:
      guard kind == .action else { return }
      try applyActionField(change, actionID: entityID, into: db)

    case .projectTitle, .projectStatus, .projectParent, .projectDueDate, .projectDeferDate,
      .projectPlannedDate, .areaTitle, .areaStatus, .areaParent:
      // Project/area client projections land in a later P5 issue; the write
      // stays in the log and replays once those tables exist.
      return
    }
  }

  // MARK: - Action projection

  /// Insert a freshly-created action. A tombstone is terminal: a re-create of an
  /// already-deleted action is ignored, matching `WorldState`.
  private static func createAction(_ action: Action, into db: Database) throws {
    let existing = try ActionRecord.find(action.id.rawValue).fetchOne(db)
    if existing?.tombstoned == true { return }
    try ActionRecord.upsert { ActionRecord(action) }.execute(db)
  }

  /// Apply one action-field write. Never touches a tombstoned row, and a write to
  /// an action not yet created is a no-op (the `WHERE` matches nothing).
  private static func applyActionField(_ change: FieldChange, actionID: UUID, into db: Database)
    throws
  {
    let live = ActionRecord.where { $0.id.eq(actionID) }.where { !$0.tombstoned }
    switch change {
    case .title(let value): try live.update { $0.title = value }.execute(db)
    case .status(let value): try live.update { $0.status = value }.execute(db)
    case .priority(let value): try live.update { $0.priority = value }.execute(db)
    case .parent(let value): try live.update { $0.parent = #bind(value) }.execute(db)
    case .dueDate(let value): try live.update { $0.dueDate = value }.execute(db)
    case .deferDate(let value): try live.update { $0.deferDate = value }.execute(db)
    case .plannedDate(let value): try live.update { $0.plannedDate = value }.execute(db)
    case .coefficient, .projectTitle, .projectStatus, .projectParent, .projectDueDate,
      .projectDeferDate, .projectPlannedDate, .areaTitle, .areaStatus, .areaParent:
      // Not an action field; the router only reaches here for action fields, so
      // these are unreachable and present for exhaustiveness only.
      return
    }
  }

  static func readCursor(_ db: Database) throws -> PullCursor {
    guard let row = try PullCursorRecord.find(PullCursorRecord.singletonID).fetchOne(db) else {
      return .initial
    }
    return PullCursor(lastSequence: row.lastSequence)
  }

  static func writeCursor(_ cursor: PullCursor, into db: Database) throws {
    try PullCursorRecord.upsert {
      PullCursorRecord(id: PullCursorRecord.singletonID, lastSequence: cursor.lastSequence)
    }.execute(db)
  }
}

// MARK: - Dependency registration

extension DatabaseClient: DependencyKey {
  public static var liveValue: DatabaseClient { .live }

  // The operations are database-agnostic; under tests they run against the
  // in-memory `defaultDatabase` installed by `bootstrapDatabase()`.
  public static var testValue: DatabaseClient { .live }
}

extension DependencyValues {
  public var databaseClient: DatabaseClient {
    get { self[DatabaseClient.self] }
    set { self[DatabaseClient.self] = newValue }
  }
}
