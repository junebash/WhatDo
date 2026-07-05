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
/// every action, project, and area is folded into its own materialized table
/// (`actions`, `projects`, `areas`). Each ``append(_:)`` writes the log row and
/// updates the projection inside one transaction, so the two never drift.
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

  /// The materialized status of the entity `mutation` targets, per its
  /// projection table (JB-260). The coefficient config has no create/delete
  /// lifecycle, so it is always `.live`.
  private static func targetStatus(
    for mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> EntityStatus {
    try await status(for: mutation.entityKind, entityID: mutation.entityID, on: connection, logger: logger)
  }

  /// The materialized status of `kind`'s row at `entityID`, per its projection
  /// table — the one query helper both ``targetStatus(for:on:logger:)`` (the
  /// entity's own kind) and ``foreignStatusMap(for:on:logger:)`` (a *foreign*
  /// kind at the same id, FU-08) share. One arm per kind with a table to check
  /// — a new create/delete-lifecycle kind adds an arm here (the compiler flags
  /// the gap).
  private static func status(
    for kind: EntityKind, entityID: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws -> EntityStatus {
    let rows: PostgresRowSequence
    switch kind {
    case .coefficientConfig: return .live
    case .action:
      rows = try await connection.query(
        "SELECT tombstoned FROM actions WHERE id = \(entityID)", logger: logger)
    case .project:
      rows = try await connection.query(
        "SELECT tombstoned FROM projects WHERE id = \(entityID)", logger: logger)
    case .area:
      rows = try await connection.query(
        "SELECT tombstoned FROM areas WHERE id = \(entityID)", logger: logger)
    }
    for try await row in rows { return try row.decode(Bool.self) ? .tombstoned : .live }
    return .unknown
  }

  /// A prefetched map of every kind `mutation` needs cross-kind occupancy
  /// checked for (FU-08), per ``SharedMutations/MutationValidation/relevantForeignKinds(_:)``
  /// — 0 extra `SELECT`s for a `setFields`/`delete`, 1 for a convert, 2 for a
  /// create.
  private static func foreignStatusMap(
    for mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> [EntityKind: EntityStatus] {
    let foreignKinds = MutationValidation.relevantForeignKinds(mutation)
    guard !foreignKinds.isEmpty else { return [:] }

    var map: [EntityKind: EntityStatus] = [:]
    for kind in foreignKinds {
      map[kind] = try await status(for: kind, entityID: mutation.entityID, on: connection, logger: logger)
    }
    return map
  }

  /// The containment-relevant snapshot of the live action `mutation` targets, so
  /// ``SharedMutations/MutationValidation`` can evaluate a `setFields` batch
  /// against the resulting state (JB-276). `nil` for a non-action target or an
  /// action not currently live — a `createAction` carries its own snapshot, and
  /// an unknown/tombstoned target is caught by the existence pass first.
  private static func currentActionContainment(
    for mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> ActionContainment? {
    guard mutation.entityKind == .action else { return nil }
    let rows = try await connection.query(
      "SELECT status, parent::text FROM actions WHERE id = \(mutation.entityID) AND tombstoned = false",
      logger: logger)
    for try await row in rows {
      let (status, parent) = try row.decode((String, String?).self)
      guard let statusCategory = ActionStatusCategory(rawValue: status) else {
        throw MutationStoreError.corruptRow("unknown action status '\(status)'")
      }
      return ActionContainment(status: statusCategory, parent: try decodeParent(parent))
    }
    return nil
  }

  /// A prefetched snapshot of every live project's and area's current parent,
  /// so ``SharedMutations/MutationValidation/cycleReason(_:containerParent:)``
  /// can walk the containment chain as an in-memory dictionary lookup rather
  /// than issuing one query per ancestor (JB-277). A node absent from the map
  /// is top-level (or not live), which ends the walk exactly like a genuine
  /// top-level container.
  ///
  /// Skipped entirely for a mutation that cannot write a container's parent
  /// field (every plain action write, a coefficient write, a delete) — those
  /// two queries would otherwise run on every single push. A `convertToProject`
  /// is the exception: its envelope kind is `.action`, but it re-materializes a
  /// container that inherits the source action's parent edge, so its cycle walk
  /// needs the ancestor map too (FU-03).
  private static func containerParentMap(
    for mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> [ContainerNode: ContainerNode] {
    let isConvertToProject: Bool
    if case .convertToProject = mutation.operation { isConvertToProject = true } else {
      isConvertToProject = false
    }
    guard mutation.entityKind == .project || mutation.entityKind == .area || isConvertToProject
    else { return [:] }

    var map: [ContainerNode: ContainerNode] = [:]

    let projectRows = try await connection.query(
      "SELECT id, parent::text FROM projects WHERE tombstoned = false", logger: logger)
    for try await row in projectRows {
      let (id, parent) = try row.decode((UUID, String?).self)
      if let parent = try decodeProjectParent(parent) {
        map[.project(ID(rawValue: id))] = ContainerNode(parent)
      }
    }

    let areaRows = try await connection.query(
      "SELECT id, parent::text FROM areas WHERE tombstoned = false", logger: logger)
    for try await row in areaRows {
      let (id, parent) = try row.decode((UUID, String?).self)
      if let parent = try decodeAreaParent(parent) { map[.area(ID(rawValue: id))] = .area(parent) }
    }

    return map
  }

  /// The materialized status of the container a non-Triage action write would
  /// file its target under, prefetched so
  /// ``SharedMutations/MutationValidation``'s containment pass can refuse a
  /// reference to a tombstoned parent (FU-02) with a synchronous lookup. Only
  /// the single node the mutation actually references is queried — via
  /// ``SharedMutations/MutationValidation/referencedActionParent(_:currentAction:)``,
  /// which already folds in `currentAction` for a `setFields` — so every other
  /// write (and a Triage or parentless result) issues no query at all.
  private static func referencedParentStatus(
    for mutation: Mutation, currentAction: ActionContainment?, on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [ContainerNode: EntityStatus] {
    guard
      let node = MutationValidation.referencedActionParent(mutation, currentAction: currentAction)
    else { return [:] }
    return [node: try await containerStatus(of: node, on: connection, logger: logger)]
  }

  /// The materialized status of one container node, per its projection table —
  /// mirroring ``targetStatus(for:on:logger:)`` for a project/area parent. A row
  /// with `tombstoned = true` is `.tombstoned`; a live row is `.live`; a missing
  /// row is `.unknown`.
  private static func containerStatus(
    of node: ContainerNode, on connection: PostgresConnection, logger: Logger
  ) async throws -> EntityStatus {
    let rows: PostgresRowSequence
    switch node {
    case .project(let id):
      rows = try await connection.query(
        "SELECT tombstoned FROM projects WHERE id = \(id.rawValue)", logger: logger)
    case .area(let id):
      rows = try await connection.query(
        "SELECT tombstoned FROM areas WHERE id = \(id.rawValue)", logger: logger)
    }
    for try await row in rows { return try row.decode(Bool.self) ? .tombstoned : .live }
    return .unknown
  }

  /// Whether the container a `convertToAction` would strip still holds a live
  /// child, prefetched so ``SharedMutations/MutationValidation``'s orphan pass
  /// (FU-03) can refuse the convert with a synchronous lookup. Only a
  /// `convertToAction` (source kind `.project`) is checked — every other write
  /// issues no query at all. The one node is `.project(entityID)`; areas never
  /// convert and are area-parented only, so no area is ever a child here.
  private static func hasChildrenMap(
    for mutation: Mutation, on connection: PostgresConnection, logger: Logger
  ) async throws -> [ContainerNode: Bool] {
    guard case .convertToAction = mutation.operation, mutation.entityKind == .project else {
      return [:]
    }
    let node = ContainerNode.project(ID(rawValue: mutation.entityID))
    return [node: try await projectHasLiveChildren(id: mutation.entityID, on: connection, logger: logger)]
  }

  /// `true` if any live action or live sub-project is currently filed under the
  /// project at `id`. Compared as `jsonb` against the same-encoded parent value,
  /// so key ordering and whitespace in the stored payload never matter.
  private static func projectHasLiveChildren(
    id: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws -> Bool {
    guard let actionParent = try encodeParent(.project(ID(rawValue: id))),
      let projectParent = try encodeProjectParent(.project(ID(rawValue: id)))
    else { return false }
    let rows = try await connection.query(
      """
      SELECT
        EXISTS (
          SELECT 1 FROM actions WHERE tombstoned = false AND parent = \(actionParent)::jsonb
        )
        OR EXISTS (
          SELECT 1 FROM projects WHERE tombstoned = false AND parent = \(projectParent)::jsonb
        )
      """, logger: logger)
    for try await row in rows { return try row.decode(Bool.self) }
    return false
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
    let containment = try await currentActionContainment(
      for: mutation, on: connection, logger: logger)
    let foreignStatuses = try await foreignStatusMap(for: mutation, on: connection, logger: logger)
    let containerParents = try await containerParentMap(
      for: mutation, on: connection, logger: logger)
    let parentStatuses = try await referencedParentStatus(
      for: mutation, currentAction: containment, on: connection, logger: logger)
    let hasChildren = try await hasChildrenMap(for: mutation, on: connection, logger: logger)
    if let reason = MutationValidation.reject(
      mutation, targetStatus: status, currentAction: containment,
      foreignStatus: { foreignStatuses[$0] ?? .unknown },
      containerParent: { containerParents[$0] },
      parentStatus: { parentStatuses[$0] ?? .unknown },
      rejectAbsentParent: true,
      hasLiveChildren: { hasChildren[$0] ?? false })
    {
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

  public func materializedProjects() async throws -> [Project] {
    let rows = try await client.query(
      """
      SELECT id, title, status, parent::text, due_date, defer_date, planned_date, created_at
      FROM projects
      WHERE tombstoned = false
      ORDER BY created_at ASC, id ASC
      """, logger: logger)

    var result: [Project] = []
    for try await row in rows { result.append(try Self.decodeProject(row)) }
    return result
  }

  public func materializedProject(id: ID<Project>) async throws -> Project? {
    let rows = try await client.query(
      """
      SELECT id, title, status, parent::text, due_date, defer_date, planned_date, created_at
      FROM projects
      WHERE id = \(id.rawValue) AND tombstoned = false
      """, logger: logger)

    for try await row in rows { return try Self.decodeProject(row) }
    return nil
  }

  public func materializedAreas() async throws -> [Area] {
    let rows = try await client.query(
      """
      SELECT id, title, status, parent::text, created_at
      FROM areas
      WHERE tombstoned = false
      ORDER BY created_at ASC, id ASC
      """, logger: logger)

    var result: [Area] = []
    for try await row in rows { result.append(try Self.decodeArea(row)) }
    return result
  }

  public func materializedArea(id: ID<Area>) async throws -> Area? {
    let rows = try await client.query(
      """
      SELECT id, title, status, parent::text, created_at
      FROM areas
      WHERE id = \(id.rawValue) AND tombstoned = false
      """, logger: logger)

    for try await row in rows { return try Self.decodeArea(row) }
    return nil
  }
}

// MARK: - Materialization

extension PostgresMutationStore {
  /// Fold `mutation` straight into the materialized tables in its own
  /// transaction, bypassing the append path's validation and log insert. A test
  /// seam (FU-06) for exercising a materialization branch that `appendOne` would
  /// reject before it could ever run — e.g. a delete against a not-yet-created
  /// id, which validation refuses as `unknownEntity` upstream. Not used by
  /// production code, which only reaches ``materialize(_:on:logger:)`` through
  /// ``appendOne(_:on:logger:)``.
  func materializeDirect(_ mutation: Mutation) async throws {
    try await client.withTransaction(logger: logger) { connection in
      try await Self.materialize(mutation, on: connection, logger: logger)
    }
  }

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

    case .createProject(let project):
      guard mutation.entityKind == .project else { return }
      try await upsertProject(project, on: connection, logger: logger)

    case .createArea(let area):
      guard mutation.entityKind == .area else { return }
      try await upsertArea(area, on: connection, logger: logger)

    case .setFields(let changes):
      for change in changes {
        try await apply(
          change, entityID: mutation.entityID, kind: mutation.entityKind, on: connection,
          logger: logger)
      }

    case .delete:
      try await applyDelete(
        entityID: mutation.entityID, kind: mutation.entityKind, on: connection, logger: logger)

    case .convertToProject:
      guard mutation.entityKind == .action else { return }
      try await convertActionToProject(entityID: mutation.entityID, on: connection, logger: logger)

    case .convertToAction:
      guard mutation.entityKind == .project else { return }
      try await convertProjectToAction(entityID: mutation.entityID, on: connection, logger: logger)
    }
  }

  // MARK: - Kind conversion (§8.4, JB-278)

  /// Convert a live action into a project at the same id, mirroring
  /// ``SharedMutations/WorldState``: the `actions` row is deleted outright —
  /// not tombstoned, the entity moved kinds rather than dying, so a later
  /// convert back can re-materialize it — and the mapped project
  /// (``SharedModels/Project/init(converting:)``) is upserted under the
  /// identical UUID. A stale action-field `UPDATE` then matches no row and is
  /// a no-op (and validation rejects such a write as `unknownEntity` before it
  /// is ever ordered). A tombstone in the destination kind is terminal, so
  /// converting into it is dropped; a convert of a not-live action is a no-op.
  private static func convertActionToProject(
    entityID: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws {
    let actionRows = try await connection.query(
      """
      SELECT id, title, status, priority, parent::text, due_date, defer_date, planned_date, created_at
      FROM actions
      WHERE id = \(entityID) AND tombstoned = false
      """, logger: logger)
    var action: Action?
    for try await row in actionRows { action = try decodeAction(row) }
    guard let action else { return }

    // A tombstone in the destination kind is terminal: the convert is dropped
    // and the entity stays an action.
    let tombstoneRows = try await connection.query(
      "SELECT tombstoned FROM projects WHERE id = \(entityID)", logger: logger)
    for try await row in tombstoneRows { if try row.decode(Bool.self) { return } }

    try await connection.query("DELETE FROM actions WHERE id = \(entityID)", logger: logger)
    try await upsertProject(Project(converting: action), on: connection, logger: logger)
  }

  /// Convert a live project into an action at the same id — the reverse of
  /// ``convertActionToProject(entityID:on:logger:)``, with the identical
  /// semantics and the shared mapping on ``SharedModels/Action/init(converting:)``.
  private static func convertProjectToAction(
    entityID: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws {
    let projectRows = try await connection.query(
      """
      SELECT id, title, status, parent::text, due_date, defer_date, planned_date, created_at
      FROM projects
      WHERE id = \(entityID) AND tombstoned = false
      """, logger: logger)
    var project: Project?
    for try await row in projectRows { project = try decodeProject(row) }
    guard let project else { return }

    // A tombstone in the destination kind is terminal: the convert is dropped
    // and the entity stays a project.
    let tombstoneRows = try await connection.query(
      "SELECT tombstoned FROM actions WHERE id = \(entityID)", logger: logger)
    for try await row in tombstoneRows { if try row.decode(Bool.self) { return } }

    try await connection.query("DELETE FROM projects WHERE id = \(entityID)", logger: logger)
    try await upsertAction(Action(converting: project), on: connection, logger: logger)
  }

  /// Route a tombstone to the projection for its ``EntityKind``. One arm per
  /// kind: a new kind adds a case here (the compiler flags the gap), leaving
  /// `action` untouched.
  ///
  /// A tombstone is *unconditional*, matching ``SharedMutations/WorldState``: it
  /// must be terminal even for an id with no materialized row yet, so a later
  /// create is ignored (the `[delete X, create X]` log leaves X dead, FU-06). A
  /// bare `UPDATE … WHERE id = X` would match no row for a never-created id and
  /// record nothing — diverging from the reference — so each arm inserts a
  /// placeholder tombstone when absent, else flips the existing row (its data is
  /// kept). This branch is unreachable on the server append path (validation
  /// rejects a delete-against-unknown as `unknownEntity` before materialize); it
  /// exists for fold parity with the reference and the client fold.
  private static func applyDelete(
    entityID: UUID, kind: EntityKind, on connection: PostgresConnection, logger: Logger
  ) async throws {
    switch kind {
    case .action:
      try await connection.query(
        """
        INSERT INTO actions (id, title, status, priority, created_at, tombstoned)
        VALUES (\(entityID), '', 'triage', 'none', 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """, logger: logger)

    case .project:
      try await connection.query(
        """
        INSERT INTO projects (id, title, status, created_at, tombstoned)
        VALUES (\(entityID), '', 'active', 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """, logger: logger)

    case .area:
      try await connection.query(
        """
        INSERT INTO areas (id, title, status, created_at, tombstoned)
        VALUES (\(entityID), '', 'active', 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """, logger: logger)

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
      .projectPlannedDate:
      guard kind == .project else { return }
      try await applyProjectField(change, projectID: entityID, on: connection, logger: logger)

    case .areaTitle, .areaStatus, .areaParent:
      guard kind == .area else { return }
      try await applyAreaField(change, areaID: entityID, on: connection, logger: logger)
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

  private static func upsertProject(
    _ project: Project, on connection: PostgresConnection, logger: Logger
  ) async throws {
    let parent = try encodeProjectParent(project.parent)
    // A tombstone is terminal: an already-deleted row ignores a re-create.
    try await connection.query(
      """
      INSERT INTO projects
        (id, title, status, parent, due_date, defer_date, planned_date, created_at, tombstoned)
      VALUES
        (\(project.id.rawValue), \(project.title), \(project.status.rawValue), \(parent)::jsonb,
         \(project.dueDate), \(project.deferDate), \(project.plannedDate), \(project.createdAt),
         false)
      ON CONFLICT (id) DO UPDATE SET
        title = EXCLUDED.title, status = EXCLUDED.status, parent = EXCLUDED.parent,
        due_date = EXCLUDED.due_date, defer_date = EXCLUDED.defer_date,
        planned_date = EXCLUDED.planned_date, created_at = EXCLUDED.created_at
      WHERE projects.tombstoned = false
      """, logger: logger)
  }

  /// Apply one project-field write to the materialized row. Writes never touch
  /// a tombstoned row, and a write to a project that has not been created yet
  /// is a no-op (the `WHERE id` matches nothing) — mirroring
  /// ``applyActionField(_:actionID:on:logger:)``.
  private static func applyProjectField(
    _ change: FieldChange, projectID: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws {
    switch change {
    case .projectTitle(let value):
      try await connection.query(
        "UPDATE projects SET title = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger)
    case .projectStatus(let value):
      try await connection.query(
        """
        UPDATE projects SET status = \(value.rawValue)
        WHERE id = \(projectID) AND tombstoned = false
        """, logger: logger)
    case .projectParent(let value):
      let parent = try encodeProjectParent(value)
      try await connection.query(
        """
        UPDATE projects SET parent = \(parent)::jsonb
        WHERE id = \(projectID) AND tombstoned = false
        """, logger: logger)
    case .projectDueDate(let value):
      try await connection.query(
        "UPDATE projects SET due_date = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger)
    case .projectDeferDate(let value):
      try await connection.query(
        "UPDATE projects SET defer_date = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger)
    case .projectPlannedDate(let value):
      try await connection.query(
        """
        UPDATE projects SET planned_date = \(value)
        WHERE id = \(projectID) AND tombstoned = false
        """, logger: logger)
    case .title, .status, .priority, .parent, .dueDate, .deferDate, .plannedDate, .coefficient,
      .areaTitle, .areaStatus, .areaParent:
      // Unreachable: the router (`apply(_:entityID:kind:…)`) intercepts these
      // non-project writes before they reach the project projection. Present
      // for exhaustiveness only.
      return
    }
  }

  private static func upsertArea(_ area: Area, on connection: PostgresConnection, logger: Logger)
    async throws
  {
    let parent = try encodeAreaParent(area.parent)
    // A tombstone is terminal: an already-deleted row ignores a re-create.
    try await connection.query(
      """
      INSERT INTO areas (id, title, status, parent, created_at, tombstoned)
      VALUES (\(area.id.rawValue), \(area.title), \(area.status.rawValue), \(parent)::jsonb,
        \(area.createdAt), false)
      ON CONFLICT (id) DO UPDATE SET
        title = EXCLUDED.title, status = EXCLUDED.status, parent = EXCLUDED.parent,
        created_at = EXCLUDED.created_at
      WHERE areas.tombstoned = false
      """, logger: logger)
  }

  /// Apply one area-field write to the materialized row. Writes never touch a
  /// tombstoned row, and a write to an area that has not been created yet is a
  /// no-op (the `WHERE id` matches nothing) — mirroring
  /// ``applyActionField(_:actionID:on:logger:)``.
  private static func applyAreaField(
    _ change: FieldChange, areaID: UUID, on connection: PostgresConnection, logger: Logger
  ) async throws {
    switch change {
    case .areaTitle(let value):
      try await connection.query(
        "UPDATE areas SET title = \(value) WHERE id = \(areaID) AND tombstoned = false",
        logger: logger)
    case .areaStatus(let value):
      try await connection.query(
        """
        UPDATE areas SET status = \(value.rawValue)
        WHERE id = \(areaID) AND tombstoned = false
        """, logger: logger)
    case .areaParent(let value):
      let parent = try encodeAreaParent(value)
      try await connection.query(
        "UPDATE areas SET parent = \(parent)::jsonb WHERE id = \(areaID) AND tombstoned = false",
        logger: logger)
    case .title, .status, .priority, .parent, .dueDate, .deferDate, .plannedDate, .coefficient,
      .projectTitle, .projectStatus, .projectParent, .projectDueDate, .projectDeferDate,
      .projectPlannedDate:
      // Unreachable: the router (`apply(_:entityID:kind:…)`) intercepts these
      // non-area writes before they reach the area projection. Present for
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

  static func encodeProjectParent(_ parent: ProjectParent?) throws -> String? {
    guard let parent else { return nil }
    let data = try JSONEncoder.whatDo.encode(parent)
    return String(decoding: data, as: UTF8.self)
  }

  static func decodeProjectParent(_ json: String?) throws -> ProjectParent? {
    guard let json, !json.isEmpty else { return nil }
    do { return try JSONDecoder.whatDo.decode(ProjectParent.self, from: Data(json.utf8)) } catch {
      throw MutationStoreError.corruptRow("project parent: \(error)")
    }
  }

  static func decodeProject(_ row: PostgresRow) throws -> Project {
    let (id, title, status, parent, dueDate, deferDate, plannedDate, createdAt) = try row.decode(
      (UUID, String, String, String?, Date?, Date?, Date?, Date).self)

    guard let statusCategory = ProjectStatusCategory(rawValue: status) else {
      throw MutationStoreError.corruptRow("unknown project status '\(status)'")
    }

    return Project(
      id: ID<Project>(rawValue: id), title: title, status: statusCategory,
      parent: try decodeProjectParent(parent), dueDate: dueDate, deferDate: deferDate,
      plannedDate: plannedDate, createdAt: createdAt)
  }

  /// An area's parent is a plain `ID<Area>?` (areas nest only under areas), but
  /// still stored as `JSONB` — mirroring ``encodeParent(_:)``/``encodeProjectParent(_:)``
  /// so the three parent columns share one shape even though only two of them
  /// are payload-carrying enums.
  static func encodeAreaParent(_ parent: ID<Area>?) throws -> String? {
    guard let parent else { return nil }
    let data = try JSONEncoder.whatDo.encode(parent)
    return String(decoding: data, as: UTF8.self)
  }

  static func decodeAreaParent(_ json: String?) throws -> ID<Area>? {
    guard let json, !json.isEmpty else { return nil }
    do { return try JSONDecoder.whatDo.decode(ID<Area>.self, from: Data(json.utf8)) } catch {
      throw MutationStoreError.corruptRow("area parent: \(error)")
    }
  }

  static func decodeArea(_ row: PostgresRow) throws -> Area {
    let (id, title, status, parent, createdAt) = try row.decode(
      (UUID, String, String, String?, Date).self)

    guard let statusCategory = AreaStatusCategory(rawValue: status) else {
      throw MutationStoreError.corruptRow("unknown area status '\(status)'")
    }

    return Area(
      id: ID<Area>(rawValue: id), title: title, status: statusCategory,
      parent: try decodeAreaParent(parent), createdAt: createdAt)
  }
}
