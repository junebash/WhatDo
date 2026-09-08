import Foundation
import Logging
import PostgresNIO
import SharedModels
import SharedMutations
import SharedUtilities
import Tagged
import ViewSpec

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

  @discardableResult public func appendBatch(
    _ mutations: [Mutation]
  ) async throws -> BatchAppendResult {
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
    for mutationID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> Int64? {
    let rows = try await connection.query(
      "SELECT sequence FROM mutation_log WHERE mutation_id = \(mutationID)",
      logger: logger
    )
    for try await row in rows { return try row.decode(Int64.self) }
    return nil
  }

  /// The materialized status of the entity `mutation` targets, per its
  /// projection table (JB-260). The coefficient config has no create/delete
  /// lifecycle, so it is always `.live`.
  private static func targetStatus(
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> EntityStatus {
    try await status(
      for: mutation.entityKind,
      entityID: mutation.entityID,
      on: connection,
      logger: logger
    )
  }

  /// The materialized status of `kind`'s row at `entityID`, per its projection
  /// table — the one query helper both ``targetStatus(for:on:logger:)`` (the
  /// entity's own kind) and ``foreignStatusMap(for:on:logger:)`` (a *foreign*
  /// kind at the same id, FU-08) share. One arm per kind with a table to check
  /// — a new create/delete-lifecycle kind adds an arm here (the compiler flags
  /// the gap).
  private static func status(
    for kind: EntityKind,
    entityID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> EntityStatus {
    let rows: PostgresRowSequence
    switch kind {
    case .coefficientConfig: return .live
    case .action:
      rows = try await connection.query(
        "SELECT tombstoned FROM actions WHERE id = \(entityID)",
        logger: logger
      )
    case .project:
      rows = try await connection.query(
        "SELECT tombstoned FROM projects WHERE id = \(entityID)",
        logger: logger
      )
    case .area:
      rows = try await connection.query(
        "SELECT tombstoned FROM areas WHERE id = \(entityID)",
        logger: logger
      )
    case .tag:
      rows = try await connection.query(
        "SELECT tombstoned FROM tags WHERE id = \(entityID)",
        logger: logger
      )
    case .tagMembership:
      rows = try await connection.query(
        "SELECT tombstoned FROM tag_memberships WHERE id = \(entityID)",
        logger: logger
      )
    case .energyOption:
      rows = try await connection.query(
        "SELECT tombstoned FROM energy_options WHERE id = \(entityID)",
        logger: logger
      )
    case .blocksLink:
      rows = try await connection.query(
        "SELECT tombstoned FROM blocks_links WHERE id = \(entityID)",
        logger: logger
      )
    case .relatesToLink:
      rows = try await connection.query(
        "SELECT tombstoned FROM relates_to_links WHERE id = \(entityID)",
        logger: logger
      )
    case .preset:
      rows = try await connection.query(
        "SELECT tombstoned FROM presets WHERE id = \(entityID)",
        logger: logger
      )
    }
    for try await row in rows { return try row.decode(Bool.self) ? .tombstoned : .live }
    return .unknown
  }

  /// A prefetched map of every kind `mutation` needs cross-kind occupancy
  /// checked for (FU-08), per ``SharedMutations/MutationValidation/relevantForeignKinds(_:)``
  /// — 0 extra `SELECT`s for a `setFields`/`delete`, 1 for a convert, 2 for a
  /// create.
  private static func foreignStatusMap(
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [EntityKind: EntityStatus] {
    let foreignKinds = MutationValidation.relevantForeignKinds(mutation)
    guard !foreignKinds.isEmpty else { return [:] }

    var map: [EntityKind: EntityStatus] = [:]
    for kind in foreignKinds {
      map[kind] = try await status(
        for: kind,
        entityID: mutation.entityID,
        on: connection,
        logger: logger
      )
    }
    return map
  }

  /// The containment-relevant snapshot of the live action `mutation` targets, so
  /// ``SharedMutations/MutationValidation`` can evaluate a `setFields` batch
  /// against the resulting state (JB-276). `nil` for a non-action target or an
  /// action not currently live — a `createAction` carries its own snapshot, and
  /// an unknown/tombstoned target is caught by the existence pass first.
  private static func currentActionContainment(
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> ActionContainment? {
    guard mutation.entityKind == .action else { return nil }
    let rows = try await connection.query(
      "SELECT status, parent::text FROM actions WHERE id = \(mutation.entityID) AND tombstoned = false",
      logger: logger
    )
    for try await row in rows {
      let (status, parent) = try row.decode((String, String?).self)
      guard let statusCategory = ActionStatusCategory(rawValue: status) else {
        throw MutationStoreError.corruptRow("unknown action status '\(status)'")
      }
      return ActionContainment(
        status: statusCategory,
        parent: try decodeJSONB(parent, context: "action parent")
      )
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
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [ContainerNode: ContainerNode] {
    let isConvertToProject: Bool
    if case .convertToProject = mutation.operation {
      isConvertToProject = true
    } else {
      isConvertToProject = false
    }
    guard mutation.entityKind == .project || mutation.entityKind == .area || isConvertToProject
    else { return [:] }

    var map: [ContainerNode: ContainerNode] = [:]

    let projectRows = try await connection.query(
      "SELECT id, parent::text FROM projects WHERE tombstoned = false",
      logger: logger
    )
    for try await row in projectRows {
      let (id, parent) = try row.decode((UUID, String?).self)
      if let parent: ProjectParent = try decodeJSONB(parent, context: "project parent") {
        map[.project(EntityID(rawValue: id))] = ContainerNode(parent)
      }
    }

    let areaRows = try await connection.query(
      "SELECT id, parent::text FROM areas WHERE tombstoned = false",
      logger: logger
    )
    for try await row in areaRows {
      let (id, parent) = try row.decode((UUID, String?).self)
      if let parent: EntityID<Area> = try decodeJSONB(parent, context: "area parent") {
        map[.area(EntityID(rawValue: id))] = .area(parent)
      }
    }

    return map
  }

  /// Every live `blocks` link, prefetched so
  /// ``SharedMutations/MutationValidation/blocksCycleReason(_:liveBlocksLinks:containmentParent:)``
  /// (DO-87/DO-50) can walk the combined containment + `blocks` graph in memory.
  /// Fetched only for a mutation that can actually close a `blocks` cycle — a
  /// `createBlocksLink` or an action/project re-parent — so a plain push issues
  /// no query at all (mirroring how ``containerParentMap(for:on:logger:)`` gates
  /// its own prefetch).
  private static func liveBlocksLinks(
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [BlocksLink] {
    guard MutationValidation.mayCloseBlocksCycle(mutation) else { return [] }
    var links: [BlocksLink] = []
    let rows = try await connection.query(
      "SELECT id, from_endpoint::text, to_endpoint::text, created_at FROM blocks_links WHERE tombstoned = false",
      logger: logger
    )
    for try await row in rows {
      let (id, from, to, createdAt) = try row.decode((UUID, String?, String?, Date).self)
      guard let fromEndpoint: BlocksEndpoint = try decodeJSONB(from, context: "blocks from"),
        let toEndpoint: BlocksEndpoint = try decodeJSONB(to, context: "blocks to")
      else { continue }
      links.append(
        BlocksLink(
          id: EntityID(rawValue: id),
          from: fromEndpoint,
          to: toEndpoint,
          createdAt: createdAt
        )
      )
    }
    return links
  }

  /// A prefetched snapshot of every live entity's containment parent, keyed by
  /// raw id — the lookup
  /// ``SharedMutations/MutationValidation/blocksCycleReason(_:liveBlocksLinks:containmentParent:)``
  /// climbs (DO-87/DO-50). Keyed by raw id (across projects, areas, **and**
  /// actions), so a `blocks` endpoint whose stored kind label went stale across
  /// a convert still resolves to whatever is live at that id. Fetched only for a
  /// mutation that can close a `blocks` cycle; empty otherwise.
  private static func containmentParentByID(
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [UUID: ContainerNode] {
    guard MutationValidation.mayCloseBlocksCycle(mutation) else { return [:] }
    var map: [UUID: ContainerNode] = [:]

    let projectRows = try await connection.query(
      "SELECT id, parent::text FROM projects WHERE tombstoned = false",
      logger: logger
    )
    for try await row in projectRows {
      let (id, parent) = try row.decode((UUID, String?).self)
      if let parent: ProjectParent = try decodeJSONB(parent, context: "project parent") {
        map[id] = ContainerNode(parent)
      }
    }

    let areaRows = try await connection.query(
      "SELECT id, parent::text FROM areas WHERE tombstoned = false",
      logger: logger
    )
    for try await row in areaRows {
      let (id, parent) = try row.decode((UUID, String?).self)
      if let parent: EntityID<Area> = try decodeJSONB(parent, context: "area parent") {
        map[id] = .area(parent)
      }
    }

    let actionRows = try await connection.query(
      "SELECT id, parent::text FROM actions WHERE tombstoned = false",
      logger: logger
    )
    for try await row in actionRows {
      let (id, parent) = try row.decode((UUID, String?).self)
      if let parent: ActionParent = try decodeJSONB(parent, context: "action parent") {
        map[id] = ContainerNode(parent)
      }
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
    for mutation: Mutation,
    currentAction: ActionContainment?,
    on connection: PostgresConnection,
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
    of node: ContainerNode,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> EntityStatus {
    let rows: PostgresRowSequence
    switch node {
    case .project(let id):
      rows = try await connection.query(
        "SELECT tombstoned FROM projects WHERE id = \(id.rawValue)",
        logger: logger
      )
    case .area(let id):
      rows = try await connection.query(
        "SELECT tombstoned FROM areas WHERE id = \(id.rawValue)",
        logger: logger
      )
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
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [ContainerNode: Bool] {
    guard case .convertToAction = mutation.operation, mutation.entityKind == .project else {
      return [:]
    }
    let node = ContainerNode.project(EntityID(rawValue: mutation.entityID))
    return [
      node: try await projectHasLiveChildren(id: mutation.entityID, on: connection, logger: logger)
    ]
  }

  /// `true` if any live action or live sub-project is currently filed under the
  /// project at `id`. Compared as `jsonb` against the same-encoded parent value,
  /// so key ordering and whitespace in the stored payload never matter.
  private static func projectHasLiveChildren(
    id: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> Bool {
    guard let actionParent = try encodeJSONB(ActionParent.project(EntityID(rawValue: id))),
      let projectParent = try encodeJSONB(ProjectParent.project(EntityID(rawValue: id)))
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
      """,
      logger: logger
    )
    for try await row in rows { return try row.decode(Bool.self) }
    return false
  }

  /// A prefetched map of every entity `mutation` names as a live **reference**
  /// (DO-113/DO-18, see ``SharedMutations/MutationValidation/referencedEntities(_:)``),
  /// keyed first by kind then by id — so
  /// ``SharedMutations/MutationValidation/referenceIntegrityReason(_:referencedStatus:rejectAbsentReference:)``
  /// can refuse a `createTagMembership`/`createBlocksLink`/`createRelatesToLink`/
  /// energy write naming a tombstoned entity with a synchronous lookup. A
  /// membership's two endpoints are of *different* kinds (an action and a
  /// tag), unlike `containerParentMap`'s single-kind `ContainerNode` map, hence
  /// the two-level keying. Issues 0 extra `SELECT`s for the overwhelming
  /// majority of mutations (a plain action title edit, a delete, a convert) —
  /// only the 0–2 entities a link/membership create or an energy write
  /// actually names are ever queried.
  private static func referencedEntityStatusMap(
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [EntityKind: [UUID: EntityStatus]] {
    let references = MutationValidation.referencedEntities(mutation)
    guard !references.isEmpty else { return [:] }
    var map: [EntityKind: [UUID: EntityStatus]] = [:]
    for reference in references {
      map[reference.kind, default: [:]][reference.id] = try await status(
        for: reference.kind,
        entityID: reference.id,
        on: connection,
        logger: logger
      )
    }
    return map
  }

  /// Whether the container `mutation` would move terminal (per
  /// ``SharedMutations/MutationValidation/terminalTransitionNode(_:)``) still
  /// has a live, non-terminal descendant, prefetched so
  /// ``SharedMutations/MutationValidation``'s terminal-descendants pass (PRD
  /// §8.4, DO-39) can refuse it with a synchronous lookup. Only the one node a
  /// terminal-transitioning `projectStatus`/`areaStatus` write actually names is
  /// checked — every other write issues no query at all — mirroring how
  /// ``hasChildrenMap(for:on:logger:)`` and ``liveBlocksLinks(for:on:logger:)``
  /// each gate their own (comparatively expensive) prefetch.
  private static func hasNonTerminalDescendantMap(
    for mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> [ContainerNode: Bool] {
    guard let node = MutationValidation.terminalTransitionNode(mutation) else { return [:] }
    return [node: try await hasNonTerminalDescendant(of: node, on: connection, logger: logger)]
  }

  /// Whether `node` has a live, non-terminal descendant anywhere in its
  /// containment subtree. There is no `WITH RECURSIVE` here: mirroring
  /// ``containmentParentByID(for:on:logger:)``/``liveBlocksLinks(for:on:logger:)``,
  /// this fetches every live action/project/area's `(id, parent, status)` once
  /// — world-bounded, not subgraph-bounded, the same tradeoff those two already
  /// make — and walks the resulting children-by-parent-id maps in Swift,
  /// short-circuiting the instant any non-terminal descendant is found. A
  /// `visited` guard mirrors ``SharedMutations/WorldState/liveDescendants(of:)``'s:
  /// containment is guaranteed acyclic elsewhere, so revisiting a node here can
  /// only mean a corrupt legacy row, and the guard stops the walk instead of
  /// looping forever.
  ///
  /// Deliberately does not stop descending at an already-terminal intermediate
  /// container — see ``SharedMutations/WorldState/liveDescendants(of:)``'s doc
  /// for why a Cancelled sub-project's own live To Do action must still count.
  private static func hasNonTerminalDescendant(
    of node: ContainerNode,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> Bool {
    var actionsByParent: [UUID: [Bool]] = [:]
    let actionRows = try await connection.query(
      "SELECT parent::text, status FROM actions WHERE tombstoned = false AND parent IS NOT NULL",
      logger: logger
    )
    for try await row in actionRows {
      let (parent, status) = try row.decode((String?, String).self)
      guard let parent: ActionParent = try decodeJSONB(parent, context: "action parent"),
        let category = ActionStatusCategory(rawValue: status)
      else { continue }
      actionsByParent[ContainerNode(parent).id, default: []].append(category.isTerminal)
    }

    var projectsByParent: [UUID: [(id: UUID, isTerminal: Bool)]] = [:]
    let projectRows = try await connection.query(
      "SELECT id, parent::text, status FROM projects WHERE tombstoned = false",
      logger: logger
    )
    for try await row in projectRows {
      let (id, parent, status) = try row.decode((UUID, String?, String).self)
      guard let category = ProjectStatusCategory(rawValue: status),
        let parent: ProjectParent = try decodeJSONB(parent, context: "project parent")
      else { continue }
      projectsByParent[ContainerNode(parent).id, default: []].append(
        (id: id, isTerminal: category.isTerminal)
      )
    }

    var areasByParent: [UUID: [(id: UUID, isTerminal: Bool)]] = [:]
    let areaRows = try await connection.query(
      "SELECT id, parent::text, status FROM areas WHERE tombstoned = false",
      logger: logger
    )
    for try await row in areaRows {
      let (id, parent, status) = try row.decode((UUID, String?, String).self)
      guard let category = AreaStatusCategory(rawValue: status),
        let parent: EntityID<Area> = try decodeJSONB(parent, context: "area parent")
      else { continue }
      areasByParent[parent.rawValue, default: []].append((id: id, isTerminal: category.isTerminal))
    }

    var visited: Set<UUID> = []
    func hasNonTerminalDescendant(under id: UUID) -> Bool {
      guard visited.insert(id).inserted else { return false }
      if actionsByParent[id]?.contains(where: { !$0 }) == true { return true }
      for project in projectsByParent[id] ?? [] {
        if !project.isTerminal || hasNonTerminalDescendant(under: project.id) { return true }
      }
      for area in areasByParent[id] ?? [] {
        if !area.isTerminal || hasNonTerminalDescendant(under: area.id) { return true }
      }
      return false
    }
    return hasNonTerminalDescendant(under: node.id)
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
    _ mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws -> AppendOutcome {
    if let sequence = try await existingSequence(
      for: mutation.id.rawValue,
      on: connection,
      logger: logger
    ) {
      var ordered = mutation
      ordered.sequence = Int(sequence)
      return .accepted(ordered)
    }

    let status = try await targetStatus(for: mutation, on: connection, logger: logger)
    let containment = try await currentActionContainment(
      for: mutation,
      on: connection,
      logger: logger
    )
    let foreignStatuses = try await foreignStatusMap(for: mutation, on: connection, logger: logger)
    let containerParents = try await containerParentMap(
      for: mutation,
      on: connection,
      logger: logger
    )
    let parentStatuses = try await referencedParentStatus(
      for: mutation,
      currentAction: containment,
      on: connection,
      logger: logger
    )
    let hasChildren = try await hasChildrenMap(for: mutation, on: connection, logger: logger)
    let blocksLinks = try await liveBlocksLinks(for: mutation, on: connection, logger: logger)
    let containmentParents = try await containmentParentByID(
      for: mutation,
      on: connection,
      logger: logger
    )
    let nonTerminalDescendants = try await hasNonTerminalDescendantMap(
      for: mutation,
      on: connection,
      logger: logger
    )
    let referencedStatuses = try await referencedEntityStatusMap(
      for: mutation,
      on: connection,
      logger: logger
    )
    if let reason = MutationValidation.reject(
      mutation,
      targetStatus: status,
      currentAction: containment,
      foreignStatus: { foreignStatuses[$0] ?? .unknown },
      containerParent: { containerParents[$0] },
      parentStatus: { parentStatuses[$0] ?? .unknown },
      rejectAbsentParent: true,
      hasLiveChildren: { hasChildren[$0] ?? false },
      liveBlocksLinks: blocksLinks,
      containmentParent: { containmentParents[$0] },
      hasNonTerminalDescendant: { nonTerminalDescendants[$0] ?? false },
      referencedStatus: { kind, id in referencedStatuses[kind]?[id] ?? .unknown },
      rejectAbsentReference: true
    ) {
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
      """,
      logger: logger
    )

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
      """,
      logger: logger
    )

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
      SELECT id, title, notes, status, priority, parent::text, due_date, defer_date, planned_date,
        created_at, time_available, energy
      FROM actions
      WHERE tombstoned = false
      ORDER BY created_at ASC, id ASC
      """,
      logger: logger
    )

    var result: [Action] = []
    for try await row in rows { result.append(try Self.decodeAction(row)) }
    return result
  }

  public func materializedAction(id: EntityID<Action>) async throws -> Action? {
    let rows = try await client.query(
      """
      SELECT id, title, notes, status, priority, parent::text, due_date, defer_date, planned_date,
        created_at, time_available, energy
      FROM actions
      WHERE id = \(id.rawValue) AND tombstoned = false
      """,
      logger: logger
    )

    for try await row in rows { return try Self.decodeAction(row) }
    return nil
  }

  public func materializedProjects() async throws -> [Project] {
    let rows = try await client.query(
      """
      SELECT id, title, notes, status, parent::text, due_date, defer_date, planned_date, created_at,
        urgency_coefficient, review_checklist::text, review_frequency, review_date
      FROM projects
      WHERE tombstoned = false
      ORDER BY created_at ASC, id ASC
      """,
      logger: logger
    )

    var result: [Project] = []
    for try await row in rows { result.append(try Self.decodeProject(row)) }
    return result
  }

  public func materializedProject(id: EntityID<Project>) async throws -> Project? {
    let rows = try await client.query(
      """
      SELECT id, title, notes, status, parent::text, due_date, defer_date, planned_date, created_at,
        urgency_coefficient, review_checklist::text, review_frequency, review_date
      FROM projects
      WHERE id = \(id.rawValue) AND tombstoned = false
      """,
      logger: logger
    )

    for try await row in rows { return try Self.decodeProject(row) }
    return nil
  }

  public func materializedAreas() async throws -> [Area] {
    let rows = try await client.query(
      """
      SELECT id, title, notes, status, parent::text, created_at, urgency_coefficient,
        review_checklist::text, review_frequency, review_date
      FROM areas
      WHERE tombstoned = false
      ORDER BY created_at ASC, id ASC
      """,
      logger: logger
    )

    var result: [Area] = []
    for try await row in rows { result.append(try Self.decodeArea(row)) }
    return result
  }

  public func materializedArea(id: EntityID<Area>) async throws -> Area? {
    let rows = try await client.query(
      """
      SELECT id, title, notes, status, parent::text, created_at, urgency_coefficient,
        review_checklist::text, review_frequency, review_date
      FROM areas
      WHERE id = \(id.rawValue) AND tombstoned = false
      """,
      logger: logger
    )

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
  static func materialize(
    _ mutation: Mutation,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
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

    case .createTag(let tag):
      guard mutation.entityKind == .tag else { return }
      try await upsertTag(tag, on: connection, logger: logger)

    case .createTagMembership(let membership):
      guard mutation.entityKind == .tagMembership else { return }
      try await upsertTagMembership(membership, on: connection, logger: logger)

    case .createEnergyOption(let option):
      guard mutation.entityKind == .energyOption else { return }
      try await upsertEnergyOption(option, on: connection, logger: logger)

    case .createBlocksLink(let link):
      guard mutation.entityKind == .blocksLink else { return }
      try await upsertBlocksLink(link, on: connection, logger: logger)

    case .createRelatesToLink(let link):
      guard mutation.entityKind == .relatesToLink else { return }
      try await upsertRelatesToLink(link, on: connection, logger: logger)

    case .createPreset(let preset):
      guard mutation.entityKind == .preset else { return }
      try await upsertPreset(preset, on: connection, logger: logger)

    case .setFields(let changes):
      for change in changes {
        try await apply(
          change,
          entityID: mutation.entityID,
          kind: mutation.entityKind,
          on: connection,
          logger: logger
        )
      }

    case .delete:
      try await applyDelete(
        entityID: mutation.entityID,
        kind: mutation.entityKind,
        on: connection,
        logger: logger
      )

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
  /// ``SharedMutations/WorldState``: the shared
  /// ``SharedMutations/convertOutcome(source:destinationTombstoned:mapping:)``
  /// seam decides (skip on a not-live source or tombstoned destination), and on
  /// convert the `actions` row is deleted outright and the mapped project
  /// (``SharedModels/Project/init(converting:)``) is upserted under the
  /// identical UUID. A stale action-field `UPDATE` then matches no row and is
  /// a no-op (and validation rejects such a write as `unknownEntity` before it
  /// is ever ordered).
  private static func convertActionToProject(
    entityID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let actionRows = try await connection.query(
      """
      SELECT id, title, notes, status, priority, parent::text, due_date, defer_date, planned_date,
        created_at, time_available, energy
      FROM actions
      WHERE id = \(entityID) AND tombstoned = false
      """,
      logger: logger
    )
    var action: Action?
    for try await row in actionRows { action = try decodeAction(row) }

    var destinationTombstoned = false
    let tombstoneRows = try await connection.query(
      "SELECT tombstoned FROM projects WHERE id = \(entityID)",
      logger: logger
    )
    for try await row in tombstoneRows { destinationTombstoned = try row.decode(Bool.self) }

    switch convertOutcome(
      source: action,
      destinationTombstoned: destinationTombstoned,
      mapping: { Project(converting: $0) }
    ) {
    case .skip: return
    case .convert(let project):
      try await connection.query("DELETE FROM actions WHERE id = \(entityID)", logger: logger)
      try await upsertProject(project, on: connection, logger: logger)
    }
  }

  /// Convert a live project into an action at the same id — the reverse of
  /// ``convertActionToProject(entityID:on:logger:)``, with the identical
  /// semantics and the shared mapping on ``SharedModels/Action/init(converting:)``.
  private static func convertProjectToAction(
    entityID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let projectRows = try await connection.query(
      """
      SELECT id, title, notes, status, parent::text, due_date, defer_date, planned_date, created_at,
        urgency_coefficient, review_checklist::text, review_frequency, review_date
      FROM projects
      WHERE id = \(entityID) AND tombstoned = false
      """,
      logger: logger
    )
    var project: Project?
    for try await row in projectRows { project = try decodeProject(row) }

    var destinationTombstoned = false
    let tombstoneRows = try await connection.query(
      "SELECT tombstoned FROM actions WHERE id = \(entityID)",
      logger: logger
    )
    for try await row in tombstoneRows { destinationTombstoned = try row.decode(Bool.self) }

    switch convertOutcome(
      source: project,
      destinationTombstoned: destinationTombstoned,
      mapping: { Action(converting: $0) }
    ) {
    case .skip: return
    case .convert(let action):
      try await connection.query("DELETE FROM projects WHERE id = \(entityID)", logger: logger)
      try await upsertAction(action, on: connection, logger: logger)
    }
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
    entityID: UUID,
    kind: EntityKind,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch kind {
    case .action:
      try await connection.query(
        """
        INSERT INTO actions (id, title, status, priority, created_at, tombstoned)
        VALUES (\(entityID), '', 'triage', 'none', 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .project:
      try await connection.query(
        """
        INSERT INTO projects (id, title, status, created_at, tombstoned)
        VALUES (\(entityID), '', 'active', 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .area:
      try await connection.query(
        """
        INSERT INTO areas (id, title, status, created_at, tombstoned)
        VALUES (\(entityID), '', 'active', 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .tag:
      try await connection.query(
        """
        INSERT INTO tags (id, name, coefficient, created_at, tombstoned)
        VALUES (\(entityID), '', 0, 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .tagMembership:
      try await connection.query(
        """
        INSERT INTO tag_memberships (id, action_id, tag_id, created_at, tombstoned)
        VALUES (\(entityID), \(entityID), \(entityID), 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .energyOption:
      try await connection.query(
        """
        INSERT INTO energy_options (id, name, sort_index, created_at, tombstoned)
        VALUES (\(entityID), '', 0, 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .blocksLink:
      let placeholder = try encodeJSONB(BlocksEndpoint.action(EntityID(rawValue: entityID)))
      try await connection.query(
        """
        INSERT INTO blocks_links (id, from_endpoint, to_endpoint, created_at, tombstoned)
        VALUES (\(entityID), \(placeholder)::jsonb, \(placeholder)::jsonb, 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .relatesToLink:
      let placeholder = try encodeJSONB(RelatesToEndpoint.action(EntityID(rawValue: entityID)))
      try await connection.query(
        """
        INSERT INTO relates_to_links (id, from_endpoint, to_endpoint, created_at, tombstoned)
        VALUES (\(entityID), \(placeholder)::jsonb, \(placeholder)::jsonb, 'epoch'::timestamptz, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .preset:
      // A default `ViewSpec()` placeholder — never surfaced (every read
      // filters `tombstoned = false`), but it must decode, so it carries a
      // well-formed empty spec rather than an invalid JSON stand-in.
      let placeholderView = try encodeJSONB(ViewSpec()) ?? "{}"
      try await connection.query(
        """
        INSERT INTO presets (id, name, view, sort_index, is_seeded, tombstoned)
        VALUES (\(entityID), '', \(placeholderView)::jsonb, 0, false, true)
        ON CONFLICT (id) DO UPDATE SET tombstoned = true
        """,
        logger: logger
      )

    case .coefficientConfig:
      // The coefficient config has no create/delete lifecycle; nothing to
      // tombstone. (Validation rejects such a delete as malformed upstream.)
      break
    }
  }

  /// Route one field write to the projection that owns its field, via
  /// ``SharedMutations/FieldChange/routed``. Each arm keeps its `guard kind ==`
  /// check as the belt-and-suspenders drop for a mispaired envelope (validation
  /// rejects one upstream); past the guard, the applier receives a per-kind
  /// field enum, so a mispaired write cannot reach the wrong projection by
  /// construction.
  private static func apply(
    _ change: FieldChange,
    entityID: UUID,
    kind: EntityKind,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch change.routed {
    case .coefficientConfig:
      // The whole coefficient config — per-priority and the DO-43 term knobs
      // alike — has no create/delete lifecycle (see
      // ``SharedMutations/CoefficientConfig``), so no existence/tombstone
      // check ever needs a materialized table for it, and no GET endpoint
      // reads it server-side. It stays in `mutation_log` only and is replayed
      // by a fresh client's initial full-log pull — the same out-of-JB-256-
      // scope reasoning the original priority-only coefficient carried.
      return

    case .action(let field):
      guard kind == .action else { return }
      try await applyActionField(field, actionID: entityID, on: connection, logger: logger)

    case .project(let field):
      guard kind == .project else { return }
      try await applyProjectField(field, projectID: entityID, on: connection, logger: logger)

    case .area(let field):
      guard kind == .area else { return }
      try await applyAreaField(field, areaID: entityID, on: connection, logger: logger)

    case .tag(let field):
      guard kind == .tag else { return }
      try await applyTagField(field, tagID: entityID, on: connection, logger: logger)

    case .energyOption(let field):
      guard kind == .energyOption else { return }
      try await applyEnergyOptionField(field, optionID: entityID, on: connection, logger: logger)

    case .preset(let field):
      guard kind == .preset else { return }
      try await applyPresetField(field, presetID: entityID, on: connection, logger: logger)
    }
  }

  private static func upsertAction(
    _ action: Action,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let parent = try encodeJSONB(action.parent)
    // First-create-wins, matching
    // ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)``:
    // `DO NOTHING` keeps any existing row — live *or* tombstoned — so a
    // create-on-live is a no-op and a tombstone stays terminal, in one clause.
    // (The prior `DO UPDATE … WHERE tombstoned = false` overwrote a live row;
    // that unconditional upsert was the DO-114 offline-seed clobber.)
    //
    // Shared with the convert path (``convertActionToProject``/
    // ``convertProjectToAction`` call this): safe there because a convert's
    // destination is always *absent* when this folds — `kindConflict` rejects a
    // live destination and ``convertOutcome`` skips a tombstoned one — so the
    // insert always fires and `DO NOTHING` never suppresses a convert write.
    try await connection.query(
      """
      INSERT INTO actions
        (id, title, notes, status, priority, parent, due_date, defer_date, planned_date, created_at,
         time_available, energy, tombstoned)
      VALUES
        (\(action.id.rawValue), \(action.title), \(action.notes), \(action.status.rawValue),
         \(action.priority.rawValue), \(parent)::jsonb, \(action.dueDate), \(action.deferDate),
         \(action.plannedDate), \(action.createdAt), \(action.timeAvailable),
         \(action.energy?.rawValue), false)
      ON CONFLICT (id) DO NOTHING
      """,
      logger: logger
    )
  }

  /// Apply one action-field write to the materialized row. Writes never touch a
  /// tombstoned row, and a write to an action that has not been created yet is a
  /// no-op (the `WHERE id` matches nothing) — mirroring ``SharedMutations/WorldState``.
  private static func applyActionField(
    _ field: FieldChange.ActionField,
    actionID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch field {
    case .title(let value):
      try await connection.query(
        "UPDATE actions SET title = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .notes(let value):
      try await connection.query(
        "UPDATE actions SET notes = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .status(let value):
      try await connection.query(
        "UPDATE actions SET status = \(value.rawValue) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .priority(let value):
      try await connection.query(
        """
        UPDATE actions SET priority = \(value.rawValue)
        WHERE id = \(actionID) AND tombstoned = false
        """,
        logger: logger
      )
    case .parent(let value):
      let parent = try encodeJSONB(value)
      try await connection.query(
        "UPDATE actions SET parent = \(parent)::jsonb WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .dueDate(let value):
      try await connection.query(
        "UPDATE actions SET due_date = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .deferDate(let value):
      try await connection.query(
        "UPDATE actions SET defer_date = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .plannedDate(let value):
      try await connection.query(
        "UPDATE actions SET planned_date = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .timeAvailable(let value):
      try await connection.query(
        "UPDATE actions SET time_available = \(value) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    case .energy(let value):
      try await connection.query(
        "UPDATE actions SET energy = \(value?.rawValue) WHERE id = \(actionID) AND tombstoned = false",
        logger: logger
      )
    }
  }

  private static func upsertProject(
    _ project: Project,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let parent = try encodeJSONB(project.parent)
    let reviewChecklist = try encodeJSONB(project.reviewChecklist)
    // First-create-wins (`DO NOTHING` keeps any existing row, live or
    // tombstoned) — mirroring ``upsertAction(_:on:logger:)``, including why the
    // clause is safe for the shared convert path.
    try await connection.query(
      """
      INSERT INTO projects
        (id, title, notes, status, parent, due_date, defer_date, planned_date, created_at,
         urgency_coefficient, review_checklist, review_frequency, review_date, tombstoned)
      VALUES
        (\(project.id.rawValue), \(project.title), \(project.notes), \(project.status.rawValue), \(parent)::jsonb,
         \(project.dueDate), \(project.deferDate), \(project.plannedDate), \(project.createdAt),
         \(project.urgencyCoefficient), \(reviewChecklist)::jsonb, \(project.reviewFrequency?.rawValue),
         \(project.reviewDate), false)
      ON CONFLICT (id) DO NOTHING
      """,
      logger: logger
    )
  }

  /// Apply one project-field write to the materialized row. Writes never touch
  /// a tombstoned row, and a write to a project that has not been created yet
  /// is a no-op (the `WHERE id` matches nothing) — mirroring
  /// ``applyActionField(_:actionID:on:logger:)``.
  private static func applyProjectField(
    _ field: FieldChange.ProjectField,
    projectID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch field {
    case .title(let value):
      try await connection.query(
        "UPDATE projects SET title = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger
      )
    case .notes(let value):
      try await connection.query(
        "UPDATE projects SET notes = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger
      )
    case .status(let value):
      try await connection.query(
        """
        UPDATE projects SET status = \(value.rawValue)
        WHERE id = \(projectID) AND tombstoned = false
        """,
        logger: logger
      )
    case .parent(let value):
      let parent = try encodeJSONB(value)
      try await connection.query(
        """
        UPDATE projects SET parent = \(parent)::jsonb
        WHERE id = \(projectID) AND tombstoned = false
        """,
        logger: logger
      )
    case .dueDate(let value):
      try await connection.query(
        "UPDATE projects SET due_date = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger
      )
    case .deferDate(let value):
      try await connection.query(
        "UPDATE projects SET defer_date = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger
      )
    case .plannedDate(let value):
      try await connection.query(
        """
        UPDATE projects SET planned_date = \(value)
        WHERE id = \(projectID) AND tombstoned = false
        """,
        logger: logger
      )
    case .urgencyCoefficient(let value):
      try await connection.query(
        """
        UPDATE projects SET urgency_coefficient = \(value)
        WHERE id = \(projectID) AND tombstoned = false
        """,
        logger: logger
      )
    case .reviewChecklist(let value):
      let encoded = try encodeJSONB(value)
      try await connection.query(
        """
        UPDATE projects SET review_checklist = \(encoded)::jsonb
        WHERE id = \(projectID) AND tombstoned = false
        """,
        logger: logger
      )
    case .reviewFrequency(let value):
      try await connection.query(
        """
        UPDATE projects SET review_frequency = \(value?.rawValue)
        WHERE id = \(projectID) AND tombstoned = false
        """,
        logger: logger
      )
    case .reviewDate(let value):
      try await connection.query(
        "UPDATE projects SET review_date = \(value) WHERE id = \(projectID) AND tombstoned = false",
        logger: logger
      )
    }
  }

  private static func upsertArea(
    _ area: Area,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let parent = try encodeJSONB(area.parent)
    let reviewChecklist = try encodeJSONB(area.reviewChecklist)
    // First-create-wins (`DO NOTHING` keeps any existing row, live or
    // tombstoned) — mirroring ``upsertAction(_:on:logger:)``.
    try await connection.query(
      """
      INSERT INTO areas
        (id, title, notes, status, parent, created_at, urgency_coefficient, review_checklist,
         review_frequency, review_date, tombstoned)
      VALUES (\(area.id.rawValue), \(area.title), \(area.notes), \(area.status.rawValue), \(parent)::jsonb,
        \(area.createdAt), \(area.urgencyCoefficient), \(reviewChecklist)::jsonb,
        \(area.reviewFrequency?.rawValue), \(area.reviewDate), false)
      ON CONFLICT (id) DO NOTHING
      """,
      logger: logger
    )
  }

  /// Apply one area-field write to the materialized row. Writes never touch a
  /// tombstoned row, and a write to an area that has not been created yet is a
  /// no-op (the `WHERE id` matches nothing) — mirroring
  /// ``applyActionField(_:actionID:on:logger:)``.
  private static func applyAreaField(
    _ field: FieldChange.AreaField,
    areaID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch field {
    case .title(let value):
      try await connection.query(
        "UPDATE areas SET title = \(value) WHERE id = \(areaID) AND tombstoned = false",
        logger: logger
      )
    case .notes(let value):
      try await connection.query(
        "UPDATE areas SET notes = \(value) WHERE id = \(areaID) AND tombstoned = false",
        logger: logger
      )
    case .status(let value):
      try await connection.query(
        """
        UPDATE areas SET status = \(value.rawValue)
        WHERE id = \(areaID) AND tombstoned = false
        """,
        logger: logger
      )
    case .parent(let value):
      let parent = try encodeJSONB(value)
      try await connection.query(
        "UPDATE areas SET parent = \(parent)::jsonb WHERE id = \(areaID) AND tombstoned = false",
        logger: logger
      )
    case .urgencyCoefficient(let value):
      try await connection.query(
        """
        UPDATE areas SET urgency_coefficient = \(value)
        WHERE id = \(areaID) AND tombstoned = false
        """,
        logger: logger
      )
    case .reviewChecklist(let value):
      let encoded = try encodeJSONB(value)
      try await connection.query(
        """
        UPDATE areas SET review_checklist = \(encoded)::jsonb
        WHERE id = \(areaID) AND tombstoned = false
        """,
        logger: logger
      )
    case .reviewFrequency(let value):
      try await connection.query(
        """
        UPDATE areas SET review_frequency = \(value?.rawValue)
        WHERE id = \(areaID) AND tombstoned = false
        """,
        logger: logger
      )
    case .reviewDate(let value):
      try await connection.query(
        "UPDATE areas SET review_date = \(value) WHERE id = \(areaID) AND tombstoned = false",
        logger: logger
      )
    }
  }

  // MARK: - Tag projection (DO-53)

  private static func upsertTag(
    _ tag: Tag,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    // First-create-wins (`DO NOTHING` keeps any existing row, live or
    // tombstoned) — mirroring ``upsertAction(_:on:logger:)``.
    try await connection.query(
      """
      INSERT INTO tags (id, name, coefficient, created_at, tombstoned)
      VALUES (\(tag.id.rawValue), \(tag.name), \(tag.coefficient), \(tag.createdAt), false)
      ON CONFLICT (id) DO NOTHING
      """,
      logger: logger
    )
  }

  /// Apply one tag-field write. Writes never touch a tombstoned row, and a
  /// write to a tag that has not been created yet is a no-op (the `WHERE id`
  /// matches nothing) — mirroring ``applyActionField(_:actionID:on:logger:)``.
  private static func applyTagField(
    _ field: FieldChange.TagField,
    tagID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch field {
    case .name(let value):
      try await connection.query(
        "UPDATE tags SET name = \(value) WHERE id = \(tagID) AND tombstoned = false",
        logger: logger
      )
    case .coefficient(let value):
      try await connection.query(
        "UPDATE tags SET coefficient = \(value) WHERE id = \(tagID) AND tombstoned = false",
        logger: logger
      )
    }
  }

  // MARK: - Tag-membership projection (DO-53)

  /// Insert a freshly-created membership row. No `setFields` counterpart — a
  /// membership either exists or doesn't (see ``SharedModels/TagMembership``).
  private static func upsertTagMembership(
    _ membership: TagMembership,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    // A tombstone is terminal: an already-deleted row ignores a re-create (this
    // is distinct from re-tagging the same action/tag pair, which always mints
    // a fresh membership id and so never hits this branch). A *live* duplicate
    // id overwrites (`DO UPDATE`) — this is an **OR-set kind**, which
    // deliberately keeps the last-write-wins overwrite the keyed kinds gave up
    // in DO-114 (see
    // ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)`` for
    // why the two families differ). It can't arise from re-tagging (that always
    // mints a fresh id), only from a genuine id collision, but the three folds
    // must still agree on what happens if one ever does.
    try await connection.query(
      """
      INSERT INTO tag_memberships (id, action_id, tag_id, created_at, tombstoned)
      VALUES (\(membership.id.rawValue), \(membership.actionID.rawValue),
        \(membership.tagID.rawValue), \(membership.createdAt), false)
      ON CONFLICT (id) DO UPDATE SET
        action_id = EXCLUDED.action_id, tag_id = EXCLUDED.tag_id,
        created_at = EXCLUDED.created_at
      WHERE tag_memberships.tombstoned = false
      """,
      logger: logger
    )
  }

  // MARK: - Energy-option projection (DO-52)

  private static func upsertEnergyOption(
    _ option: EnergyOption,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    // First-create-wins (`DO NOTHING` keeps any existing row, live or
    // tombstoned) — mirroring ``upsertAction(_:on:logger:)``. One of the two
    // shipped-default seeded kinds (with presets), so this is the fold that
    // makes an offline-seeded default option no-op against the account's own.
    try await connection.query(
      """
      INSERT INTO energy_options (id, name, sort_index, created_at, tombstoned)
      VALUES (\(option.id.rawValue), \(option.name), \(Int64(option.sortIndex)),
        \(option.createdAt), false)
      ON CONFLICT (id) DO NOTHING
      """,
      logger: logger
    )
  }

  /// Apply one energy-option field write (rename or reorder). Writes never
  /// touch a tombstoned row, and a write to an option that has not been
  /// created yet is a no-op (the `WHERE id` matches nothing) — mirroring
  /// ``applyActionField(_:actionID:on:logger:)``.
  private static func applyEnergyOptionField(
    _ field: FieldChange.EnergyOptionField,
    optionID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch field {
    case .name(let value):
      try await connection.query(
        "UPDATE energy_options SET name = \(value) WHERE id = \(optionID) AND tombstoned = false",
        logger: logger
      )
    case .sortIndex(let value):
      try await connection.query(
        """
        UPDATE energy_options SET sort_index = \(Int64(value))
        WHERE id = \(optionID) AND tombstoned = false
        """,
        logger: logger
      )
    }
  }

  // MARK: - Blocks-link projection (DO-51)

  /// Insert a freshly-created blocks link. No `setFields` counterpart — a
  /// link is only ever created or deleted, never edited in place (see
  /// ``SharedModels/BlocksLink``).
  private static func upsertBlocksLink(
    _ link: BlocksLink,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let from = try encodeJSONB(link.from)
    let to = try encodeJSONB(link.to)
    // A tombstone is terminal: an already-deleted row ignores a re-create. A
    // *live* duplicate id overwrites instead (`DO UPDATE`) — this is an
    // **OR-set kind**, which keeps last-write-wins where the keyed kinds moved
    // to first-create-wins in DO-114 (see
    // ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)``). All
    // three folds still agree on a genuine id collision.
    try await connection.query(
      """
      INSERT INTO blocks_links (id, from_endpoint, to_endpoint, created_at, tombstoned)
      VALUES (\(link.id.rawValue), \(from)::jsonb, \(to)::jsonb, \(link.createdAt), false)
      ON CONFLICT (id) DO UPDATE SET
        from_endpoint = EXCLUDED.from_endpoint, to_endpoint = EXCLUDED.to_endpoint,
        created_at = EXCLUDED.created_at
      WHERE blocks_links.tombstoned = false
      """,
      logger: logger
    )
  }

  // MARK: - Relates-to-link projection (DO-51)

  /// Insert a freshly-created relates-to link — mirroring
  /// ``upsertBlocksLink(_:on:logger:)`` (including the live-duplicate-id
  /// overwrite semantics).
  private static func upsertRelatesToLink(
    _ link: RelatesToLink,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let from = try encodeJSONB(link.from)
    let to = try encodeJSONB(link.to)
    try await connection.query(
      """
      INSERT INTO relates_to_links (id, from_endpoint, to_endpoint, created_at, tombstoned)
      VALUES (\(link.id.rawValue), \(from)::jsonb, \(to)::jsonb, \(link.createdAt), false)
      ON CONFLICT (id) DO UPDATE SET
        from_endpoint = EXCLUDED.from_endpoint, to_endpoint = EXCLUDED.to_endpoint,
        created_at = EXCLUDED.created_at
      WHERE relates_to_links.tombstoned = false
      """,
      logger: logger
    )
  }

  // MARK: - Preset projection (DO-35)

  private static func upsertPreset(
    _ preset: Preset,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    let view = try encodeJSONB(preset.view)
    // First-create-wins (`DO NOTHING` keeps any existing row, live or
    // tombstoned) — mirroring ``upsertAction(_:on:logger:)``. This is the
    // server-side fold that makes an offline-seeded default `create(Today)`
    // no-op against the account's already-materialized (possibly renamed)
    // Today rather than clobbering it (DO-114).
    try await connection.query(
      """
      INSERT INTO presets (id, name, view, sort_index, is_seeded, tombstoned)
      VALUES (\(preset.id.rawValue), \(preset.name), \(view)::jsonb, \(Int64(preset.sortIndex)),
        \(preset.isSeeded), false)
      ON CONFLICT (id) DO NOTHING
      """,
      logger: logger
    )
  }

  /// Apply one preset-field write. Writes never touch a tombstoned row, and a
  /// write to a preset that has not been created yet is a no-op (the `WHERE
  /// id` matches nothing) — mirroring ``applyActionField(_:actionID:on:logger:)``.
  /// No `is_seeded` arm: that column is create-only (see
  /// ``ViewSpec/Preset/isSeeded``'s doc), so no `FieldChange.PresetField`
  /// case ever reaches here for it.
  private static func applyPresetField(
    _ field: FieldChange.PresetField,
    presetID: UUID,
    on connection: PostgresConnection,
    logger: Logger
  ) async throws {
    switch field {
    case .name(let value):
      try await connection.query(
        "UPDATE presets SET name = \(value) WHERE id = \(presetID) AND tombstoned = false",
        logger: logger
      )
    case .view(let value):
      let view = try encodeJSONB(value)
      try await connection.query(
        "UPDATE presets SET view = \(view)::jsonb WHERE id = \(presetID) AND tombstoned = false",
        logger: logger
      )
    case .sortIndex(let value):
      try await connection.query(
        """
        UPDATE presets SET sort_index = \(Int64(value))
        WHERE id = \(presetID) AND tombstoned = false
        """,
        logger: logger
      )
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

  /// The one shape every `JSONB` parent column shares: `nil` in ↔ SQL `NULL`
  /// out, and `JSONEncoder.whatDo` bytes otherwise — so stored values compare
  /// as `jsonb` against freshly encoded ones (``projectHasLiveChildren``). The
  /// value type varies per column (`ActionParent`, `ProjectParent`, a bare
  /// `EntityID<Area>`), so the pair is generic over any `Codable` value.
  static func encodeJSONB<Value: Encodable>(_ value: Value?) throws -> String? {
    guard let value else { return nil }
    let data = try JSONEncoder.whatDo.encode(value)
    return String(decoding: data, as: UTF8.self)
  }

  /// `context` names the column in the ``MutationStoreError/corruptRow(_:)``
  /// message (e.g. `"action parent"`), preserving per-column diagnostics.
  static func decodeJSONB<Value: Decodable>(_ json: String?, context: String) throws -> Value? {
    guard let json, !json.isEmpty else { return nil }
    do { return try JSONDecoder.whatDo.decode(Value.self, from: Data(json.utf8)) } catch {
      throw MutationStoreError.corruptRow("\(context): \(error)")
    }
  }

  static func decodeAction(_ row: PostgresRow) throws -> Action {
    let (
      id, title, notes, status, priority, parent, dueDate, deferDate, plannedDate, createdAt,
      timeAvailable, energy
    ) = try row.decode(
      (UUID, String, String?, String, String, String?, Date?, Date?, Date?, Date, Int?, UUID?).self
    )

    guard let statusCategory = ActionStatusCategory(rawValue: status) else {
      throw MutationStoreError.corruptRow("unknown action status '\(status)'")
    }
    guard let priorityLevel = Priority(rawValue: priority) else {
      throw MutationStoreError.corruptRow("unknown action priority '\(priority)'")
    }

    return Action(
      id: EntityID<Action>(rawValue: id),
      title: title,
      notes: notes,
      status: statusCategory,
      priority: priorityLevel,
      parent: try decodeJSONB(parent, context: "action parent"),
      dueDate: dueDate,
      deferDate: deferDate,
      plannedDate: plannedDate,
      createdAt: createdAt,
      timeAvailable: timeAvailable,
      energy: energy.map(EntityID<EnergyOption>.init(rawValue:))
    )
  }

  static func decodeProject(_ row: PostgresRow) throws -> Project {
    let (
      id, title, notes, status, parent, dueDate, deferDate, plannedDate, createdAt,
      urgencyCoefficient, reviewChecklist, reviewFrequency, reviewDate
    ) = try row.decode(
      (
        UUID, String, String?, String, String?, Date?, Date?, Date?, Date, Double?, String?,
        String?, Date?
      ).self
    )

    guard let statusCategory = ProjectStatusCategory(rawValue: status) else {
      throw MutationStoreError.corruptRow("unknown project status '\(status)'")
    }

    return Project(
      id: EntityID<Project>(rawValue: id),
      title: title,
      notes: notes,
      status: statusCategory,
      parent: try decodeJSONB(parent, context: "project parent"),
      dueDate: dueDate,
      deferDate: deferDate,
      plannedDate: plannedDate,
      createdAt: createdAt,
      urgencyCoefficient: urgencyCoefficient,
      reviewChecklist: try decodeReviewChecklist(reviewChecklist),
      reviewFrequency: try decodeReviewFrequency(reviewFrequency),
      reviewDate: reviewDate
    )
  }

  static func decodeArea(_ row: PostgresRow) throws -> Area {
    let (
      id, title, notes, status, parent, createdAt, urgencyCoefficient, reviewChecklist,
      reviewFrequency, reviewDate
    ) = try row.decode(
      (UUID, String, String?, String, String?, Date, Double?, String?, String?, Date?).self
    )

    guard let statusCategory = AreaStatusCategory(rawValue: status) else {
      throw MutationStoreError.corruptRow("unknown area status '\(status)'")
    }

    return Area(
      id: EntityID<Area>(rawValue: id),
      title: title,
      notes: notes,
      status: statusCategory,
      parent: try decodeJSONB(parent, context: "area parent"),
      createdAt: createdAt,
      urgencyCoefficient: urgencyCoefficient,
      reviewChecklist: try decodeReviewChecklist(reviewChecklist),
      reviewFrequency: try decodeReviewFrequency(reviewFrequency),
      reviewDate: reviewDate
    )
  }

  /// Decode a `review_checklist::text` cell into the flat checklist (DO-27). A
  /// `NULL`/empty cell reads as an empty checklist rather than an error — the
  /// column has a `'[]'` default, so this only guards a legacy row predating the
  /// migration's backfill.
  private static func decodeReviewChecklist(_ json: String?) throws -> [String] {
    try decodeJSONB(json, context: "review checklist") ?? []
  }

  /// Decode a `review_frequency` raw token into a ``ReviewFrequency`` (DO-27).
  /// `NULL` reads as "no cadence"; an unrecognized token is a corrupt row rather
  /// than a silently dropped cadence.
  private static func decodeReviewFrequency(_ raw: String?) throws -> ReviewFrequency? {
    guard let raw else { return nil }
    guard let frequency = ReviewFrequency(rawValue: raw) else {
      throw MutationStoreError.corruptRow("unknown review frequency '\(raw)'")
    }
    return frequency
  }
}
