import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import ViewSpec

/// The client's local store, as a `swift-dependencies` dependency (PRD §8.10).
///
/// ``DatabaseClient`` is the write side of the local-first store: it folds
/// mutations into the materialized tables and maintains the outbox and pull
/// cursor. The read side is the SQLite database itself — the list UI observes
/// ``ActionRecord``/``ProjectRecord``/``AreaRecord``/``CoefficientRecord``
/// reactively with `@FetchAll`/`@FetchOne` against
/// ``Dependencies/DependencyValues/defaultDatabase``, so reads need no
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
  public var acknowledge: @Sendable (_ ids: [EntityID<Mutation>]) throws -> Void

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
    acknowledge: @escaping @Sendable ([EntityID<Mutation>]) throws -> Void,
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
        // Enforce the §8.1/§8.4 containment invariant and the §8.1/§8.10 cycle
        // invariant at the optimistic write — the identical rules the server
        // applies at reconcile (JB-276, JB-277) — so an illegal write is
        // refused up front rather than applied locally only to be rolled back
        // after a server reject. Existence/tombstone checks stay the server's
        // authoritative call — the client tolerates writes to not-yet-synced
        // entities.
        // `containmentReason`'s `parentStatus` closure can't itself throw, but
        // the SQLite read underneath it can — stash the first read failure and
        // surface it after the (synchronous, pure) pass finishes rather than
        // silently treating a lookup failure as "not tombstoned".
        // The well-formedness pass is pure and runs first, as it does inside
        // the server's `reject` — the containment and cycle passes below are
        // entitled to assume a surviving batch writes each field at most once.
        if let malformed = MutationValidation.malformedReason(mutation) {
          throw DatabaseClientError.rejected(malformed)
        }
        // DO-113/DO-18: refuse minting a *fresh* reference to an
        // already-tombstoned entity locally — a createTagMembership/
        // createBlocksLink/createRelatesToLink whose endpoint is dead, or a
        // setFields writing a tombstoned energy option — the create-side half
        // of the dangling-reference decision (the delete-side half is
        // ``SharedMutations/ReferenceCascade``, minted by the caller deleting
        // the referenced entity). `rejectAbsentReference` stays `false`
        // (permissive), mirroring the containment pass below: a reference to
        // an entity that simply hasn't synced to this device yet must not
        // spuriously block the write.
        var referenceLookupError: (any Error)?
        let referenceIntegrity = MutationValidation.referenceIntegrityReason(mutation) { kind, id in
          do { return try referencedEntityStatus(of: kind, id: id, in: db) } catch {
            referenceLookupError = error
            return .unknown
          }
        }
        if let referenceLookupError { throw referenceLookupError }
        if let referenceIntegrity { throw DatabaseClientError.rejected(referenceIntegrity) }
        let currentAction = try currentActionContainment(mutation, in: db)
        var parentLookupError: (any Error)?
        let containment = MutationValidation.containmentReason(
          mutation,
          currentAction: currentAction
        ) { node in
          do { return try containerStatus(of: node, in: db) } catch {
            parentLookupError = error
            return .unknown
          }
        }
        if let parentLookupError { throw parentLookupError }
        if let containment { throw DatabaseClientError.rejected(containment) }
        // `cycleReason`'s lookup closure can't itself throw, but the SQLite
        // read underneath it can — stash the first read failure and surface it
        // after the (synchronous, pure) walk finishes rather than silently
        // treating a lookup failure as "top-level". `currentAction` feeds the
        // convert arm: a `convertToProject` inherits the source action's parent
        // edge, which the walk must inspect to catch a convert-induced loop
        // (FU-03).
        var containerLookupError: (any Error)?
        let cycle = MutationValidation.cycleReason(mutation, currentAction: currentAction) { node in
          do { return try containerParent(of: node, in: db) } catch {
            containerLookupError = error
            return nil
          }
        }
        if let containerLookupError { throw containerLookupError }
        if let cycle { throw DatabaseClientError.rejected(cycle) }
        // The combined containment + `blocks` cycle pass (DO-87/DO-50): a new
        // `blocks` link, or a re-parent seen *through* existing blocks edges,
        // that would close a permanent-deadlock cycle is refused with the same
        // `.cycle` reason as a containment cycle. Only the two mutations that can
        // close such a cycle fetch the blocks graph at all; the parent lookup's
        // SQLite reads are stashed and surfaced like the walks above.
        if MutationValidation.mayCloseBlocksCycle(mutation) {
          let liveBlocksLinks = try BlocksLinkRecord.live.fetchAll(db).map(\.link)
          var blocksLookupError: (any Error)?
          let blocksCycle = MutationValidation.blocksCycleReason(
            mutation,
            liveBlocksLinks: liveBlocksLinks
          ) { id in
            do { return try containmentParent(ofID: id, in: db) } catch {
              blocksLookupError = error
              return nil
            }
          }
          if let blocksLookupError { throw blocksLookupError }
          if let blocksCycle { throw DatabaseClientError.rejected(blocksCycle) }
        }
        // A `convertToAction` strips the project's container node; refuse it
        // while any live action or sub-project is still filed under it, rather
        // than orphaning them into dangling edges (FU-03).
        var childLookupError: (any Error)?
        let orphan = MutationValidation.orphanReason(mutation) { node in
          do { return try hasLiveChildren(of: node, in: db) } catch {
            childLookupError = error
            return false
          }
        }
        if let childLookupError { throw childLookupError }
        if let orphan { throw DatabaseClientError.rejected(orphan) }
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
        // Re-fold the still-pending outbox on top of the just-folded batch, so a
        // local unsequenced write keeps its materialized effect. Per
        // ``SharedMutations/WorldState/totallyOrdered(_:)`` an unsequenced
        // (still-pending) write sorts *after* every sequenced write, so it must
        // be the last writer for each field it touches — but a pulled sequenced
        // mutation, folded straight onto the tables above, can clobber that
        // field's value or (for the row-presence ``CoefficientRecord``)
        // resurrect a row a pending Reset deleted (DO-123). Re-materializing the
        // outbox restores the total order the reject-path
        // ``rebuildFromServerLog`` already preserves, applied incrementally on
        // each ordinary pull. The id-match outbox delete above runs first, so an
        // own mutation the server just sequenced is gone before this re-fold and
        // is not replayed as if still unsequenced. Idempotent, so re-folding
        // entries the batch didn't touch is a harmless rewrite of their values.
        try refoldPendingOutbox(into: db)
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
        try ProjectRecord.delete().execute(db)
        try AreaRecord.delete().execute(db)
        try CoefficientRecord.delete().execute(db)
        try CoefficientConfigRecord.delete().execute(db)
        try TagRecord.delete().execute(db)
        try TagMembershipRecord.delete().execute(db)
        try EnergyOptionRecord.delete().execute(db)
        try BlocksLinkRecord.delete().execute(db)
        try RelatesToLinkRecord.delete().execute(db)
        try PresetRecord.delete().execute(db)
        // Fold the authoritative log, then re-fold the still-pending outbox on
        // top so un-acknowledged optimistic writes are preserved.
        for mutation in serverLog { try materialize(mutation, into: db) }
        try refoldPendingOutbox(into: db)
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
    }
  )
}

// MARK: - Validation

extension DatabaseClient {
  /// The containment-relevant snapshot of the live action `mutation` targets, so
  /// the optimistic-write path can run ``SharedMutations/MutationValidation``'s
  /// containment rule against the resulting state (JB-276). `nil` for a
  /// non-action target or an action not currently live in the local projection.
  static func currentActionContainment(
    _ mutation: Mutation,
    in db: Database
  ) throws -> ActionContainment? {
    guard mutation.entityKind == .action,
      let record = try ActionRecord.where({ $0.id.eq(mutation.entityID) }).where({ !$0.tombstoned })
        .fetchOne(db)
    else { return nil }
    return ActionContainment(status: record.status, parent: record.parent)
  }

  /// The current parent of a container node, per the materialized
  /// `ProjectRecord`/`AreaRecord` tables — the lookup
  /// ``SharedMutations/MutationValidation/cycleReason(_:containerParent:)``
  /// walks to detect a proposed reparent that would close a loop (JB-277).
  /// `nil` for a top-level or not-yet-materialized (or tombstoned) node, which
  /// ends the walk exactly like a genuine top-level container.
  static func containerParent(of node: ContainerNode, in db: Database) throws -> ContainerNode? {
    switch node {
    case .project(let id):
      guard
        let record = try ProjectRecord.where({ $0.id.eq(id.rawValue) }).where({ !$0.tombstoned })
          .fetchOne(db)
      else { return nil }
      return record.parent.map(ContainerNode.init)

    case .area(let id):
      guard
        let record = try AreaRecord.where({ $0.id.eq(id.rawValue) }).where({ !$0.tombstoned })
          .fetchOne(db)
      else { return nil }
      return record.parent.map { .area(EntityID(rawValue: $0)) }
    }
  }

  /// The containment parent of any entity id, resolved by whichever kind is
  /// live at that id (project, area, or action) — the lookup
  /// ``SharedMutations/MutationValidation/blocksCycleReason(_:liveBlocksLinks:containmentParent:)``
  /// walks to detect a combined containment + `blocks` cycle (DO-87/DO-50).
  /// Resolving by raw id keeps the walk correct even for a `blocks` endpoint
  /// whose stored kind label went stale across a convert. `nil` for a top-level
  /// or not-live id, which ends the walk like a genuine top-level container.
  static func containmentParent(ofID id: UUID, in db: Database) throws -> ContainerNode? {
    if let record = try ProjectRecord.where({ $0.id.eq(id) }).where({ !$0.tombstoned }).fetchOne(db)
    {
      return record.parent.map(ContainerNode.init)
    }
    if let record = try AreaRecord.where({ $0.id.eq(id) }).where({ !$0.tombstoned }).fetchOne(db) {
      return record.parent.map { .area(EntityID(rawValue: $0)) }
    }
    if let record = try ActionRecord.where({ $0.id.eq(id) }).where({ !$0.tombstoned }).fetchOne(db)
    {
      return record.parent.map(ContainerNode.init)
    }
    return nil
  }

  /// The materialized status of a container node, per the local
  /// `ProjectRecord`/`AreaRecord` tables — the lookup
  /// ``SharedMutations/MutationValidation``'s containment pass consults to
  /// refuse filing a non-Triage action under a tombstoned parent (FU-02). A
  /// node with no row is `.unknown` (the client tolerates a parent it hasn't
  /// synced yet — existence stays the server's authoritative call); a
  /// tombstoned row is `.tombstoned`; a live row is `.live`.
  static func containerStatus(of node: ContainerNode, in db: Database) throws -> EntityStatus {
    switch node {
    case .project(let id):
      guard let record = try ProjectRecord.where({ $0.id.eq(id.rawValue) }).fetchOne(db) else {
        return .unknown
      }
      return record.tombstoned ? .tombstoned : .live

    case .area(let id):
      guard let record = try AreaRecord.where({ $0.id.eq(id.rawValue) }).fetchOne(db) else {
        return .unknown
      }
      return record.tombstoned ? .tombstoned : .live
    }
  }

  /// Whether a container node still holds any live child, per the local
  /// `ActionRecord`/`ProjectRecord` tables — the lookup
  /// ``SharedMutations/MutationValidation/orphanReason(_:hasLiveChildren:)``
  /// consults to refuse a `convertToAction` that would orphan the items filed
  /// under the project it strips away (FU-03). Only a project node is ever
  /// asked (a convert's source is a project); an area is never a convert source,
  /// so `.area` has no children to check here and answers `false`.
  static func hasLiveChildren(of node: ContainerNode, in db: Database) throws -> Bool {
    switch node {
    case .project(let id):
      // The parent columns are JSON-encoded enums, so filter on the decoded
      // domain value rather than a fragile encoded-JSON `WHERE` comparison.
      let childAction = try ActionRecord.where { !$0.tombstoned }.fetchAll(db).contains {
        $0.parent == .project(id)
      }
      if childAction { return true }
      return try ProjectRecord.where { !$0.tombstoned }.fetchAll(db).contains {
        $0.parent == .project(id)
      }

    case .area: return false
    }
  }

  /// The materialized status of one entity, per the local table for `kind` —
  /// the lookup ``SharedMutations/MutationValidation/referenceIntegrityReason(_:referencedStatus:rejectAbsentReference:)``
  /// (DO-113/DO-18) consults for the 0–2 entities a `createTagMembership`/
  /// `createBlocksLink`/`createRelatesToLink`/energy write actually names. A
  /// row with no local record is `.unknown` (the client tolerates a reference
  /// that simply hasn't synced to this device yet — existence stays the
  /// server's authoritative call, mirroring ``containerStatus(of:in:)``); a
  /// tombstoned row is `.tombstoned`; a live row is `.live`. The three
  /// link/membership kinds, presets, and the coefficient config are never
  /// named by ``SharedMutations/MutationValidation/referencedEntities(_:)``,
  /// so they fall through to the permissive default without a table to check.
  static func referencedEntityStatus(
    of kind: EntityKind,
    id: UUID,
    in db: Database
  ) throws -> EntityStatus {
    switch kind {
    case .action:
      guard let record = try ActionRecord.find(id).fetchOne(db) else { return .unknown }
      return record.tombstoned ? .tombstoned : .live
    case .project:
      guard let record = try ProjectRecord.find(id).fetchOne(db) else { return .unknown }
      return record.tombstoned ? .tombstoned : .live
    case .area:
      guard let record = try AreaRecord.find(id).fetchOne(db) else { return .unknown }
      return record.tombstoned ? .tombstoned : .live
    case .tag:
      guard let record = try TagRecord.find(id).fetchOne(db) else { return .unknown }
      return record.tombstoned ? .tombstoned : .live
    case .energyOption:
      guard let record = try EnergyOptionRecord.find(id).fetchOne(db) else { return .unknown }
      return record.tombstoned ? .tombstoned : .live
    case .tagMembership, .blocksLink, .relatesToLink, .preset, .coefficientConfig: return .live
    }
  }
}

/// A local write the client refused before it touched the materialized tables or
/// the outbox.
///
/// The client applies the identical pure validation passes the server does —
/// well-formedness (FU-11), the §8.1/§8.4 containment invariant (JB-276), the
/// §8.1/§8.10 cycle walk (JB-277), and the FU-03 orphan rule — so an illegal
/// write fails fast at the optimistic write instead of being applied and then
/// rolled back after a server reject. Existence/tombstone checks stay the
/// server's authoritative call. It is a `LocalizedError` so the list UI can
/// show the reason directly.
public enum DatabaseClientError: Error, Equatable, Sendable {
  /// The mutation failed ``SharedMutations/MutationValidation`` locally.
  case rejected(MutationRejectionReason)
}

extension DatabaseClientError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .rejected(.missingParent): return "A non-Triage action must have a parent."
    case .rejected(.tombstonedReference): return "That item was deleted."
    case .rejected(.unknownEntity): return "That item does not exist."
    case .rejected(.malformedOperation): return "That change is not valid for this item."
    case .rejected(.cycle): return "That change would create a cycle."
    case .rejected(.kindConflict): return "An item of a different kind already exists there."
    case .rejected(.wouldOrphanChildren): return "That item still has things filed under it."
    case .rejected(.terminalRequiresResolvedDescendants):
      return "That still has unfinished items — cancel the remaining items first."
    }
  }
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

    case .createProject(let project):
      guard mutation.entityKind == .project else { return }
      try createProject(project, into: db)

    case .createArea(let area):
      guard mutation.entityKind == .area else { return }
      try createArea(area, into: db)

    case .createTag(let tag):
      guard mutation.entityKind == .tag else { return }
      try createTag(tag, into: db)

    case .createTagMembership(let membership):
      guard mutation.entityKind == .tagMembership else { return }
      try createTagMembership(membership, into: db)

    case .createEnergyOption(let option):
      guard mutation.entityKind == .energyOption else { return }
      try createEnergyOption(option, into: db)

    case .createBlocksLink(let link):
      guard mutation.entityKind == .blocksLink else { return }
      try createBlocksLink(link, into: db)

    case .createRelatesToLink(let link):
      guard mutation.entityKind == .relatesToLink else { return }
      try createRelatesToLink(link, into: db)

    case .createPreset(let preset):
      guard mutation.entityKind == .preset else { return }
      try createPreset(preset, into: db)

    case .setFields(let changes):
      for change in changes {
        try apply(change, entityID: mutation.entityID, kind: mutation.entityKind, into: db)
      }

    case .delete: try applyDelete(entityID: mutation.entityID, kind: mutation.entityKind, into: db)

    case .convertToProject:
      guard mutation.entityKind == .action else { return }
      try convertActionToProject(entityID: mutation.entityID, into: db)

    case .convertToAction:
      guard mutation.entityKind == .project else { return }
      try convertProjectToAction(entityID: mutation.entityID, into: db)
    }
  }

  // MARK: - Kind conversion (§8.4, JB-278)

  /// Convert a live action into a project at the same id, mirroring
  /// ``SharedMutations/WorldState``: the shared
  /// ``SharedMutations/convertOutcome(source:destinationTombstoned:mapping:)``
  /// seam decides (skip on a not-live source or tombstoned destination), and on
  /// convert the actions row is removed outright and the mapped project
  /// (``SharedModels/Project/init(converting:)``) is upserted under the
  /// identical UUID. A stale action-field write then matches no live row and
  /// is dropped.
  private static func convertActionToProject(entityID: UUID, into db: Database) throws {
    let source = try ActionRecord.where({ $0.id.eq(entityID) }).where({ !$0.tombstoned }).fetchOne(
      db
    )
    let destinationTombstoned = try ProjectRecord.find(entityID).fetchOne(db)?.tombstoned == true
    switch convertOutcome(
      source: source,
      destinationTombstoned: destinationTombstoned,
      mapping: { Project(converting: $0.action) }
    ) {
    case .skip: return
    case .convert(let project):
      try ActionRecord.where { $0.id.eq(entityID) }.delete().execute(db)
      try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
    }
  }

  /// Convert a live project into an action at the same id — the reverse of
  /// ``convertActionToProject(entityID:into:)``, with the identical semantics
  /// and the shared mapping on ``SharedModels/Action/init(converting:)``.
  private static func convertProjectToAction(entityID: UUID, into db: Database) throws {
    let source = try ProjectRecord.where({ $0.id.eq(entityID) }).where({ !$0.tombstoned }).fetchOne(
      db
    )
    let destinationTombstoned = try ActionRecord.find(entityID).fetchOne(db)?.tombstoned == true
    switch convertOutcome(
      source: source,
      destinationTombstoned: destinationTombstoned,
      mapping: { Action(converting: $0.project) }
    ) {
    case .skip: return
    case .convert(let action):
      try ProjectRecord.where { $0.id.eq(entityID) }.delete().execute(db)
      try ActionRecord.upsert { ActionRecord(action) }.execute(db)
    }
  }

  /// Route a tombstone to the table for its ``EntityKind``. One arm per kind: a
  /// new kind adds a case here (the compiler flags the gap), leaving `action`
  /// untouched.
  ///
  /// A tombstone is *unconditional*, matching ``SharedMutations/WorldState``: it
  /// must be terminal even for an id that was never created locally, so a later
  /// create is ignored (the `[delete X, create X]` log leaves X dead, FU-06).
  /// The optimistic client path deliberately tolerates a delete for a not-yet-
  /// synced id, so an update-in-place `WHERE id = X` would match no row and
  /// record nothing — diverging from the reference. Each arm therefore inserts a
  /// placeholder tombstone row when none exists, else flips the existing row.
  /// The placeholder's fields are never surfaced (every read filters
  /// `!tombstoned`), but they must decode, so it carries valid enum raws.
  private static func applyDelete(entityID: UUID, kind: EntityKind, into db: Database) throws {
    switch kind {
    case .action:
      if try ActionRecord.find(entityID).fetchOne(db) == nil {
        try ActionRecord.upsert {
          ActionRecord(
            id: entityID,
            title: "",
            status: .triage,
            priority: .none,
            parent: nil,
            dueDate: nil,
            deferDate: nil,
            plannedDate: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            timeAvailable: nil,
            energy: nil,
            tombstoned: true
          )
        }.execute(db)
      } else {
        try ActionRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(db)
      }

    case .project:
      if try ProjectRecord.find(entityID).fetchOne(db) == nil {
        try ProjectRecord.upsert {
          ProjectRecord(
            id: entityID,
            title: "",
            status: .active,
            parent: nil,
            dueDate: nil,
            deferDate: nil,
            plannedDate: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            urgencyCoefficient: nil,
            reviewChecklist: [],
            reviewFrequency: nil,
            reviewDate: nil,
            tombstoned: true
          )
        }.execute(db)
      } else {
        try ProjectRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(db)
      }

    case .area:
      if try AreaRecord.find(entityID).fetchOne(db) == nil {
        try AreaRecord.upsert {
          AreaRecord(
            id: entityID,
            title: "",
            status: .active,
            parent: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            urgencyCoefficient: nil,
            reviewChecklist: [],
            reviewFrequency: nil,
            reviewDate: nil,
            tombstoned: true
          )
        }.execute(db)
      } else {
        try AreaRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(db)
      }

    case .tag:
      if try TagRecord.find(entityID).fetchOne(db) == nil {
        try TagRecord.upsert {
          TagRecord(
            id: entityID,
            name: "",
            coefficient: 0,
            createdAt: Date(timeIntervalSince1970: 0),
            tombstoned: true
          )
        }.execute(db)
      } else {
        try TagRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(db)
      }

    case .tagMembership:
      if try TagMembershipRecord.find(entityID).fetchOne(db) == nil {
        try TagMembershipRecord.upsert {
          TagMembershipRecord(
            id: entityID,
            actionID: UUID(),
            tagID: UUID(),
            createdAt: Date(timeIntervalSince1970: 0),
            tombstoned: true
          )
        }.execute(db)
      } else {
        try TagMembershipRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }
          .execute(db)
      }

    case .energyOption:
      if try EnergyOptionRecord.find(entityID).fetchOne(db) == nil {
        try EnergyOptionRecord.upsert {
          EnergyOptionRecord(
            id: entityID,
            name: "",
            sortIndex: 0,
            createdAt: Date(timeIntervalSince1970: 0),
            tombstoned: true
          )
        }.execute(db)
      } else {
        try EnergyOptionRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(
          db
        )
      }

    case .blocksLink:
      if try BlocksLinkRecord.find(entityID).fetchOne(db) == nil {
        let placeholder = BlocksEndpoint.action(SharedUtilities.EntityID(rawValue: entityID))
        try BlocksLinkRecord.upsert {
          BlocksLinkRecord(
            id: entityID,
            from: placeholder,
            to: placeholder,
            createdAt: Date(timeIntervalSince1970: 0),
            tombstoned: true
          )
        }.execute(db)
      } else {
        try BlocksLinkRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(
          db
        )
      }

    case .relatesToLink:
      if try RelatesToLinkRecord.find(entityID).fetchOne(db) == nil {
        let placeholder = RelatesToEndpoint.action(SharedUtilities.EntityID(rawValue: entityID))
        try RelatesToLinkRecord.upsert {
          RelatesToLinkRecord(
            id: entityID,
            from: placeholder,
            to: placeholder,
            createdAt: Date(timeIntervalSince1970: 0),
            tombstoned: true
          )
        }.execute(db)
      } else {
        try RelatesToLinkRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }
          .execute(db)
      }

    case .preset:
      if try PresetRecord.find(entityID).fetchOne(db) == nil {
        try PresetRecord.upsert {
          PresetRecord(
            id: entityID,
            name: "",
            view: ViewSpec(),
            sortIndex: 0,
            isSeeded: false,
            tombstoned: true
          )
        }.execute(db)
      } else {
        try PresetRecord.where { $0.id.eq(entityID) }.update { $0.tombstoned = true }.execute(db)
      }

    case .coefficientConfig:
      // The coefficient config has no create/delete lifecycle; nothing to
      // tombstone. (Validation rejects such a delete as malformed upstream.)
      break
    }
  }

  /// Route one field write to the table that owns its field, via
  /// ``SharedMutations/FieldChange/routed``. Each arm keeps its `guard kind ==`
  /// check — a `.coefficient` write against an action envelope, say, is a
  /// mispaired write the malformed pass rejects, dropped here to stay in step
  /// with `WorldState.apply` (which drops any change whose owning kind
  /// disagrees with the envelope) and the server fold. Past the guard, the
  /// applier receives a per-kind field enum, so a mispaired write cannot reach
  /// the wrong table by construction.
  private static func apply(
    _ change: FieldChange,
    entityID: UUID,
    kind: EntityKind,
    into db: Database
  ) throws {
    switch change.routed {
    case .coefficientConfig(let field):
      guard kind == .coefficientConfig else { return }
      try applyCoefficientConfigField(field, into: db)

    case .action(let field):
      guard kind == .action else { return }
      try applyActionField(field, actionID: entityID, into: db)

    case .project(let field):
      guard kind == .project else { return }
      try applyProjectField(field, projectID: entityID, into: db)

    case .area(let field):
      guard kind == .area else { return }
      try applyAreaField(field, areaID: entityID, into: db)

    case .tag(let field):
      guard kind == .tag else { return }
      try applyTagField(field, tagID: entityID, into: db)

    case .energyOption(let field):
      guard kind == .energyOption else { return }
      try applyEnergyOptionField(field, optionID: entityID, into: db)

    case .preset(let field):
      guard kind == .preset else { return }
      try applyPresetField(field, presetID: entityID, into: db)
    }
  }

  // MARK: - Coefficient-config projection (DO-43)

  /// Apply one coefficient-config field write. Per-priority writes go straight
  /// to ``CoefficientRecord`` (unchanged since the vertical slice, one row per
  /// priority — never clobbers another level); unlike the singleton table,
  /// ``CoefficientRecord/value`` is `NOT NULL` (row presence itself is the
  /// override flag, per ``AppFeature/SettingsModel/priorityKnobs``'s doc), so
  /// a `nil` write (DO-123's Reset) **deletes** the row instead of upserting
  /// one — the row-absent state a fresh, never-overridden priority already
  /// starts in. Every other knob lives as its own column on the singleton
  /// ``CoefficientConfigRecord`` row, so it is applied as a targeted
  /// per-column `UPDATE` after ensuring the row exists — **never** a full-row
  /// upsert, which would silently reset every already-set knob back to `nil`
  /// on each new field write (a `dueCoefficient` write must never clobber an
  /// earlier `plannedCap`), and `nil` here writes SQL `NULL` through the same
  /// targeted `UPDATE`, exactly like any other value. Mirrors
  /// ``SharedMutations/WorldState/applyCoefficientConfigField(_:)``: this
  /// entity has no create lifecycle, so a field's first write is what brings
  /// it into existence.
  private static func applyCoefficientConfigField(
    _ field: FieldChange.CoefficientConfigField,
    into db: Database
  ) throws {
    switch field {
    case .priority(let priority, let value):
      if let value {
        try CoefficientRecord.upsert { CoefficientRecord(priority: priority, value: value) }
          .execute(db)
      } else {
        try CoefficientRecord.where { $0.priority.eq(priority) }.delete().execute(db)
      }

    case .due(let value):
      try ensureCoefficientConfigRow(in: db)
      try CoefficientConfigRecord.current.update { $0.dueCoefficient = #bind(value) }.execute(db)

    case .plannedCoefficient(let value):
      try ensureCoefficientConfigRow(in: db)
      try CoefficientConfigRecord.current.update { $0.plannedCoefficient = #bind(value) }.execute(
        db
      )

    case .plannedBaseBoost(let value):
      try ensureCoefficientConfigRow(in: db)
      try CoefficientConfigRecord.current.update { $0.plannedBaseBoost = #bind(value) }.execute(db)

    case .plannedGrowthPerDay(let value):
      try ensureCoefficientConfigRow(in: db)
      try CoefficientConfigRecord.current.update { $0.plannedGrowthPerDay = #bind(value) }.execute(
        db
      )

    case .plannedCap(let value):
      try ensureCoefficientConfigRow(in: db)
      try CoefficientConfigRecord.current.update { $0.plannedCap = #bind(value) }.execute(db)

    case .triageModifier(let value):
      try ensureCoefficientConfigRow(in: db)
      try CoefficientConfigRecord.current.update { $0.triageModifierCoefficient = #bind(value) }
        .execute(db)

    case .blockingMagnitude(let value):
      try ensureCoefficientConfigRow(in: db)
      try CoefficientConfigRecord.current.update { $0.blockingMagnitudeCoefficient = #bind(value) }
        .execute(db)
    }
  }

  /// Insert the all-`nil` singleton coefficient-config row if this is the
  /// first term-knob write the client has ever folded. Idempotent — a later
  /// call when the row already exists is a no-op — so every field write can
  /// call it unconditionally before its targeted column `UPDATE`.
  private static func ensureCoefficientConfigRow(in db: Database) throws {
    if try CoefficientConfigRecord.current.fetchOne(db) == nil {
      try CoefficientConfigRecord.upsert { CoefficientConfigRecord() }.execute(db)
    }
  }

  // MARK: - Action projection

  /// Insert a freshly-created action. First-create-wins, matching
  /// ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)``: a
  /// create is applied only when nothing already occupies the id — a live row
  /// is kept untouched (create-on-live is a no-op) and a tombstone is terminal.
  /// For a normally-created action (a fresh UUID) the id is always absent here;
  /// the live-duplicate branch guards the well-known-id seeding race.
  private static func createAction(_ action: Action, into db: Database) throws {
    guard try ActionRecord.find(action.id.rawValue).fetchOne(db) == nil else { return }
    try ActionRecord.upsert { ActionRecord(action) }.execute(db)
  }

  /// Apply one action-field write. Never touches a tombstoned row, and a write to
  /// an action not yet created is a no-op (the `WHERE` matches nothing).
  private static func applyActionField(
    _ field: FieldChange.ActionField,
    actionID: UUID,
    into db: Database
  ) throws {
    let live = ActionRecord.where { $0.id.eq(actionID) }.where { !$0.tombstoned }
    switch field {
    case .title(let value): try live.update { $0.title = value }.execute(db)
    case .status(let value): try live.update { $0.status = value }.execute(db)
    case .priority(let value): try live.update { $0.priority = value }.execute(db)
    case .parent(let value): try live.update { $0.parent = #bind(value) }.execute(db)
    case .dueDate(let value): try live.update { $0.dueDate = value }.execute(db)
    case .deferDate(let value): try live.update { $0.deferDate = value }.execute(db)
    case .plannedDate(let value): try live.update { $0.plannedDate = value }.execute(db)
    case .timeAvailable(let value): try live.update { $0.timeAvailable = value }.execute(db)
    case .energy(let value): try live.update { $0.energy = value?.rawValue }.execute(db)
    }
  }

  // MARK: - Project projection

  /// Insert a freshly-created project. First-create-wins: applied only when the
  /// id is absent — a live row is kept, a tombstone is terminal — mirroring
  /// ``createAction(_:into:)``.
  private static func createProject(_ project: Project, into db: Database) throws {
    guard try ProjectRecord.find(project.id.rawValue).fetchOne(db) == nil else { return }
    try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
  }

  /// Apply one project-field write. Never touches a tombstoned row, and a write
  /// to a project not yet created is a no-op (the `WHERE` matches nothing) —
  /// mirroring ``applyActionField(_:actionID:into:)``.
  private static func applyProjectField(
    _ field: FieldChange.ProjectField,
    projectID: UUID,
    into db: Database
  ) throws {
    let live = ProjectRecord.where { $0.id.eq(projectID) }.where { !$0.tombstoned }
    switch field {
    case .title(let value): try live.update { $0.title = value }.execute(db)
    case .status(let value): try live.update { $0.status = value }.execute(db)
    case .parent(let value): try live.update { $0.parent = #bind(value) }.execute(db)
    case .dueDate(let value): try live.update { $0.dueDate = value }.execute(db)
    case .deferDate(let value): try live.update { $0.deferDate = value }.execute(db)
    case .plannedDate(let value): try live.update { $0.plannedDate = value }.execute(db)
    case .urgencyCoefficient(let value):
      try live.update { $0.urgencyCoefficient = value }.execute(db)
    case .reviewChecklist(let value):
      try live.update { $0.reviewChecklist = #bind(value) }.execute(db)
    case .reviewFrequency(let value): try live.update { $0.reviewFrequency = value }.execute(db)
    case .reviewDate(let value): try live.update { $0.reviewDate = value }.execute(db)
    }
  }

  // MARK: - Area projection

  /// Insert a freshly-created area. First-create-wins: applied only when the id
  /// is absent — a live row is kept, a tombstone is terminal — mirroring
  /// ``createAction(_:into:)``.
  private static func createArea(_ area: Area, into db: Database) throws {
    guard try AreaRecord.find(area.id.rawValue).fetchOne(db) == nil else { return }
    try AreaRecord.upsert { AreaRecord(area) }.execute(db)
  }

  /// Apply one area-field write. Never touches a tombstoned row, and a write to
  /// an area not yet created is a no-op (the `WHERE` matches nothing) —
  /// mirroring ``applyActionField(_:actionID:into:)``.
  private static func applyAreaField(
    _ field: FieldChange.AreaField,
    areaID: UUID,
    into db: Database
  ) throws {
    let live = AreaRecord.where { $0.id.eq(areaID) }.where { !$0.tombstoned }
    switch field {
    case .title(let value): try live.update { $0.title = value }.execute(db)
    case .status(let value): try live.update { $0.status = value }.execute(db)
    case .parent(let value): try live.update { $0.parent = value?.rawValue }.execute(db)
    case .urgencyCoefficient(let value):
      try live.update { $0.urgencyCoefficient = value }.execute(db)
    case .reviewChecklist(let value):
      try live.update { $0.reviewChecklist = #bind(value) }.execute(db)
    case .reviewFrequency(let value): try live.update { $0.reviewFrequency = value }.execute(db)
    case .reviewDate(let value): try live.update { $0.reviewDate = value }.execute(db)
    }
  }

  // MARK: - Tag projection (DO-53)

  /// Insert a freshly-created tag. First-create-wins: applied only when the id
  /// is absent — a live row is kept, a tombstone is terminal — mirroring
  /// ``createAction(_:into:)``.
  private static func createTag(_ tag: Tag, into db: Database) throws {
    guard try TagRecord.find(tag.id.rawValue).fetchOne(db) == nil else { return }
    try TagRecord.upsert { TagRecord(tag) }.execute(db)
  }

  /// Apply one tag-field write. Never touches a tombstoned row, and a write to
  /// a tag not yet created is a no-op (the `WHERE` matches nothing) —
  /// mirroring ``applyActionField(_:actionID:into:)``.
  private static func applyTagField(
    _ field: FieldChange.TagField,
    tagID: UUID,
    into db: Database
  ) throws {
    let live = TagRecord.where { $0.id.eq(tagID) }.where { !$0.tombstoned }
    switch field {
    case .name(let value): try live.update { $0.name = value }.execute(db)
    case .coefficient(let value): try live.update { $0.coefficient = value }.execute(db)
    }
  }

  // MARK: - Tag-membership projection (DO-53)

  /// Insert a freshly-created membership row. A tombstone is terminal: a
  /// re-create at the same membership id is ignored, matching `WorldState`.
  /// Re-tagging the same `(actionID, tagID)` pair after untagging mints a
  /// *new* membership id rather than reaching this "already tombstoned"
  /// branch — see ``SharedModels/TagMembership``.
  ///
  /// **OR-set kind: a create on a *live* id overwrites** (W2), unlike the
  /// keyed kinds above — see
  /// ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)`` for
  /// why the two families differ.
  private static func createTagMembership(_ membership: TagMembership, into db: Database) throws {
    let existing = try TagMembershipRecord.find(membership.id.rawValue).fetchOne(db)
    if existing?.tombstoned == true { return }
    try TagMembershipRecord.upsert { TagMembershipRecord(membership) }.execute(db)
  }

  // MARK: - Energy-option projection (DO-52)

  /// Insert a freshly-created energy option. First-create-wins: applied only
  /// when the id is absent — a live row is kept, a tombstone is terminal —
  /// mirroring ``createAction(_:into:)``. One of the two shipped-default seeded
  /// kinds (with ``ViewSpec/Preset``), so its live-duplicate branch is the
  /// DO-114 offline-seeding race.
  private static func createEnergyOption(_ option: EnergyOption, into db: Database) throws {
    guard try EnergyOptionRecord.find(option.id.rawValue).fetchOne(db) == nil else { return }
    try EnergyOptionRecord.upsert { EnergyOptionRecord(option) }.execute(db)
  }

  /// Apply one energy-option field write (rename or reorder). Never touches a
  /// tombstoned row, and a write to an option not yet created is a no-op (the
  /// `WHERE` matches nothing) — mirroring ``applyActionField(_:actionID:into:)``.
  private static func applyEnergyOptionField(
    _ field: FieldChange.EnergyOptionField,
    optionID: UUID,
    into db: Database
  ) throws {
    let live = EnergyOptionRecord.where { $0.id.eq(optionID) }.where { !$0.tombstoned }
    switch field {
    case .name(let value): try live.update { $0.name = value }.execute(db)
    case .sortIndex(let value): try live.update { $0.sortIndex = value }.execute(db)
    }
  }

  // MARK: - Blocks-link projection (DO-51)

  /// Insert a freshly-created blocks link. A tombstone is terminal: a
  /// re-create at the same link id is ignored, matching `WorldState`. No
  /// field appliers exist for this kind — see ``SharedModels/BlocksLink``.
  ///
  /// **OR-set kind: a create on a *live* id overwrites** (W2), unlike the
  /// keyed kinds — see
  /// ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)``.
  private static func createBlocksLink(_ link: BlocksLink, into db: Database) throws {
    let existing = try BlocksLinkRecord.find(link.id.rawValue).fetchOne(db)
    if existing?.tombstoned == true { return }
    try BlocksLinkRecord.upsert { BlocksLinkRecord(link) }.execute(db)
  }

  // MARK: - Relates-to-link projection (DO-51)

  /// Insert a freshly-created relates-to link. A tombstone is terminal: a
  /// re-create at the same link id is ignored, matching `WorldState` —
  /// mirroring the blocks-link creator above, including its OR-set live-
  /// duplicate overwrite (W2).
  private static func createRelatesToLink(_ link: RelatesToLink, into db: Database) throws {
    let existing = try RelatesToLinkRecord.find(link.id.rawValue).fetchOne(db)
    if existing?.tombstoned == true { return }
    try RelatesToLinkRecord.upsert { RelatesToLinkRecord(link) }.execute(db)
  }

  // MARK: - Preset projection (DO-35)

  /// Insert a freshly-created preset. First-create-wins: applied only when the
  /// id is absent — a live row is kept untouched (create-on-live is a no-op)
  /// and a tombstone is terminal — matching
  /// ``SharedMutations/WorldState/applyCreate(_:entityID:)-(Preset,_)`` (see
  /// there for the full DO-114 rationale). This is exactly what makes an
  /// offline-seeded default `create(Today)` fold as a no-op against the
  /// account's already-materialized (possibly renamed) Today rather than
  /// clobbering it.
  private static func createPreset(_ preset: Preset, into db: Database) throws {
    guard try PresetRecord.find(preset.id.rawValue).fetchOne(db) == nil else { return }
    try PresetRecord.upsert { PresetRecord(preset) }.execute(db)
  }

  /// Apply one preset-field write. Never touches a tombstoned row, and a
  /// write to a preset not yet created is a no-op (the `WHERE` matches
  /// nothing) — mirroring ``applyActionField(_:actionID:into:)``. `isSeeded`
  /// has no setter here: it is create-only (see
  /// ``ViewSpec/Preset/isSeeded``'s doc), so no `FieldChange.PresetField`
  /// case exists for it.
  private static func applyPresetField(
    _ field: FieldChange.PresetField,
    presetID: UUID,
    into db: Database
  ) throws {
    let live = PresetRecord.where { $0.id.eq(presetID) }.where { !$0.tombstoned }
    switch field {
    case .name(let value): try live.update { $0.name = value }.execute(db)
    case .view(let value): try live.update { $0.view = #bind(value) }.execute(db)
    case .sortIndex(let value): try live.update { $0.sortIndex = value }.execute(db)
    }
  }

  /// Re-materialize every still-pending outbox mutation on top of the current
  /// tables, in FIFO push order (``OutboxRecord/pending`` sorts by client
  /// timestamp then id — the same tiebreak
  /// ``SharedMutations/WorldState/totallyOrdered(_:)`` uses for unsequenced
  /// writes). This is the single source of truth for the "unsequenced writes
  /// sort last" discipline: both ``applyServerMutations`` (each ordinary pull)
  /// and ``rebuildFromServerLog`` (the reject path) call it after folding
  /// server-ordered state, so a pending optimistic write always survives a
  /// racing pulled write to the same row. Like the reference fold, it does not
  /// re-validate — validation lives at ``enqueue`` and the server's reject, not
  /// in the fold — and ``materialize`` is idempotent, so the re-fold is safe
  /// against effects that already exist.
  static func refoldPendingOutbox(into db: Database) throws {
    for record in try OutboxRecord.pending.fetchAll(db) {
      try materialize(record.mutation, into: db)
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
