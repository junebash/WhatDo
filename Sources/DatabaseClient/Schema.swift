import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Tagged
import ViewSpec

// The client's local-first store (PRD §8.10). It is a persistent projection of
// the same append-only mutation log the server folds into Postgres: a
// materialized view of live entity state (``ActionRecord`` + ``ProjectRecord``
// + ``AreaRecord`` + ``CoefficientRecord``),
// plus a local ``OutboxRecord`` of not-yet-acknowledged mutations and a single
// ``PullCursorRecord`` bookmarking how far through the server-ordered log this
// client has read. The list UI observes the materialized tables reactively with
// `@FetchAll`/`@FetchOne`; ``DatabaseClient`` writes to them.
//
// The materialized records mirror the ``SharedModels`` value types rather than
// storing them directly, because those types are pure and platform-free (they
// also compile on the Linux server) and must not depend on SQLiteData. Each
// record therefore carries `init(_:)`/`value` conversions to its domain type.

// MARK: - Query representations

// The `String`-raw domain enums gain a SQLite column representation here, on
// the client side only, so ``SharedModels`` stays free of any persistence
// dependency. `QueryBindable` is satisfied for free via their `RawValue: String`.
extension Priority: QueryBindable {}

extension ActionStatusCategory: QueryBindable {}

extension ProjectStatusCategory: QueryBindable {}

extension AreaStatusCategory: QueryBindable {}

extension ReviewFrequency: QueryBindable {}

// MARK: - ActionRecord

/// The materialized state of one ``SharedModels/Action`` (plus a `tombstoned`
/// flag), mirroring the server's `actions` projection. Tombstoned rows are kept
/// so a soft-delete is terminal — a later write or re-create is ignored — exactly
/// as ``SharedMutations/WorldState`` models it.
@Table("actions") public struct ActionRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var title: String
  public var status: ActionStatusCategory
  public var priority: Priority
  @Column(as: ActionParent?.JSONRepresentation.self) public var parent: ActionParent?
  public var dueDate: Date?
  public var deferDate: Date?
  public var plannedDate: Date?
  public var createdAt: Date
  public var timeAvailable: Int?
  public var energy: UUID?
  public var tombstoned: Bool

  public init(
    id: UUID,
    title: String,
    status: ActionStatusCategory,
    priority: Priority,
    parent: ActionParent?,
    dueDate: Date?,
    deferDate: Date?,
    plannedDate: Date?,
    createdAt: Date,
    timeAvailable: Int?,
    energy: UUID?,
    tombstoned: Bool
  ) {
    self.id = id
    self.title = title
    self.status = status
    self.priority = priority
    self.parent = parent
    self.dueDate = dueDate
    self.deferDate = deferDate
    self.plannedDate = plannedDate
    self.createdAt = createdAt
    self.timeAvailable = timeAvailable
    self.energy = energy
    self.tombstoned = tombstoned
  }
}

extension ActionRecord {
  /// The set of live (non-tombstoned) actions, in the same stable order the
  /// server materializer uses (creation time, then id).
  public static let live = ActionRecord.where { !$0.tombstoned }.order { ($0.createdAt, $0.id) }

  /// Live (non-tombstoned), Triage-status actions, oldest-first — the Inbox
  /// surface's source of truth (PRD §8.4/§8.6): every action captured but not
  /// yet clarified, in capture order so the oldest surfaces first for
  /// processing. A named query, not client-side filtering of ``live``, for the
  /// same reason ``live`` is one: the predicate is queryable, so it belongs
  /// beside ``live`` where every consumer shares one definition — `InboxModel`
  /// today, and an optional sidebar Triage-count badge reusing it later.
  public static let triage = ActionRecord.where { !$0.tombstoned }.where {
    $0.status.eq(ActionStatusCategory.triage)
  }.order { ($0.createdAt, $0.id) }

  /// Build a record from a domain ``SharedModels/Action``.
  public init(_ action: Action, tombstoned: Bool = false) {
    self.init(
      id: action.id.rawValue,
      title: action.title,
      status: action.status,
      priority: action.priority,
      parent: action.parent,
      dueDate: action.dueDate,
      deferDate: action.deferDate,
      plannedDate: action.plannedDate,
      createdAt: action.createdAt,
      timeAvailable: action.timeAvailable,
      energy: action.energy?.rawValue,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/Action`` this row materializes.
  public var action: Action {
    Action(
      id: SharedUtilities.EntityID<Action>(rawValue: id),
      title: title,
      status: status,
      priority: priority,
      parent: parent,
      dueDate: dueDate,
      deferDate: deferDate,
      plannedDate: plannedDate,
      createdAt: createdAt,
      timeAvailable: timeAvailable,
      energy: energy.map(SharedUtilities.EntityID<EnergyOption>.init(rawValue:))
    )
  }
}

// MARK: - ProjectRecord

/// The materialized state of one ``SharedModels/Project`` (plus a `tombstoned`
/// flag), mirroring the server's `projects` projection. Tombstoned rows are kept
/// so a soft-delete is terminal — a later write or re-create is ignored — exactly
/// as ``SharedMutations/WorldState`` models it.
@Table("projects") public struct ProjectRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var title: String
  public var status: ProjectStatusCategory
  @Column(as: ProjectParent?.JSONRepresentation.self) public var parent: ProjectParent?
  public var dueDate: Date?
  public var deferDate: Date?
  public var plannedDate: Date?
  public var createdAt: Date
  public var urgencyCoefficient: Double?
  /// The flat review checklist (DO-27), stored as one JSON column — the whole
  /// list is replaced atomically, mirroring ``PresetRecord/view``.
  @Column(as: [String].JSONRepresentation.self) public var reviewChecklist: [String]
  public var reviewFrequency: ReviewFrequency?
  public var reviewDate: Date?
  public var tombstoned: Bool

  public init(
    id: UUID,
    title: String,
    status: ProjectStatusCategory,
    parent: ProjectParent?,
    dueDate: Date?,
    deferDate: Date?,
    plannedDate: Date?,
    createdAt: Date,
    urgencyCoefficient: Double?,
    reviewChecklist: [String],
    reviewFrequency: ReviewFrequency?,
    reviewDate: Date?,
    tombstoned: Bool
  ) {
    self.id = id
    self.title = title
    self.status = status
    self.parent = parent
    self.dueDate = dueDate
    self.deferDate = deferDate
    self.plannedDate = plannedDate
    self.createdAt = createdAt
    self.urgencyCoefficient = urgencyCoefficient
    self.reviewChecklist = reviewChecklist
    self.reviewFrequency = reviewFrequency
    self.reviewDate = reviewDate
    self.tombstoned = tombstoned
  }
}

extension ProjectRecord {
  /// The set of live (non-tombstoned) projects, in the same stable order the
  /// server materializer uses (creation time, then id).
  public static let live = ProjectRecord.where { !$0.tombstoned }.order { ($0.createdAt, $0.id) }

  /// Build a record from a domain ``SharedModels/Project``.
  public init(_ project: Project, tombstoned: Bool = false) {
    self.init(
      id: project.id.rawValue,
      title: project.title,
      status: project.status,
      parent: project.parent,
      dueDate: project.dueDate,
      deferDate: project.deferDate,
      plannedDate: project.plannedDate,
      createdAt: project.createdAt,
      urgencyCoefficient: project.urgencyCoefficient,
      reviewChecklist: project.reviewChecklist,
      reviewFrequency: project.reviewFrequency,
      reviewDate: project.reviewDate,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/Project`` this row materializes.
  public var project: Project {
    Project(
      id: SharedUtilities.EntityID<Project>(rawValue: id),
      title: title,
      status: status,
      parent: parent,
      dueDate: dueDate,
      deferDate: deferDate,
      plannedDate: plannedDate,
      createdAt: createdAt,
      urgencyCoefficient: urgencyCoefficient,
      reviewChecklist: reviewChecklist,
      reviewFrequency: reviewFrequency,
      reviewDate: reviewDate
    )
  }
}

// MARK: - AreaRecord

/// The materialized state of one ``SharedModels/Area`` (plus a `tombstoned`
/// flag), mirroring the server's `areas` projection. Tombstoned rows are kept
/// so a soft-delete is terminal — a later write or re-create is ignored — exactly
/// as ``SharedMutations/WorldState`` models it.
///
/// An area's parent is a plain `EntityID<Area>?` (areas nest only under areas, PRD
/// §8.1), so unlike ``ActionRecord``/``ProjectRecord`` the column is a bare
/// optional UUID rather than a JSON-encoded parent enum.
@Table("areas") public struct AreaRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var title: String
  public var status: AreaStatusCategory
  public var parent: UUID?
  public var createdAt: Date
  public var urgencyCoefficient: Double?
  /// The flat review checklist (DO-27) — see ``ProjectRecord/reviewChecklist``.
  @Column(as: [String].JSONRepresentation.self) public var reviewChecklist: [String]
  public var reviewFrequency: ReviewFrequency?
  public var reviewDate: Date?
  public var tombstoned: Bool

  public init(
    id: UUID,
    title: String,
    status: AreaStatusCategory,
    parent: UUID?,
    createdAt: Date,
    urgencyCoefficient: Double?,
    reviewChecklist: [String],
    reviewFrequency: ReviewFrequency?,
    reviewDate: Date?,
    tombstoned: Bool
  ) {
    self.id = id
    self.title = title
    self.status = status
    self.parent = parent
    self.createdAt = createdAt
    self.urgencyCoefficient = urgencyCoefficient
    self.reviewChecklist = reviewChecklist
    self.reviewFrequency = reviewFrequency
    self.reviewDate = reviewDate
    self.tombstoned = tombstoned
  }
}

extension AreaRecord {
  /// The set of live (non-tombstoned) areas, in the same stable order the
  /// server materializer uses (creation time, then id).
  public static let live = AreaRecord.where { !$0.tombstoned }.order { ($0.createdAt, $0.id) }

  /// Build a record from a domain ``SharedModels/Area``.
  public init(_ area: Area, tombstoned: Bool = false) {
    self.init(
      id: area.id.rawValue,
      title: area.title,
      status: area.status,
      parent: area.parent?.rawValue,
      createdAt: area.createdAt,
      urgencyCoefficient: area.urgencyCoefficient,
      reviewChecklist: area.reviewChecklist,
      reviewFrequency: area.reviewFrequency,
      reviewDate: area.reviewDate,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/Area`` this row materializes.
  public var area: Area {
    Area(
      id: SharedUtilities.EntityID<Area>(rawValue: id),
      title: title,
      status: status,
      parent: parent.map(SharedUtilities.EntityID<Area>.init(rawValue:)),
      createdAt: createdAt,
      urgencyCoefficient: urgencyCoefficient,
      reviewChecklist: reviewChecklist,
      reviewFrequency: reviewFrequency,
      reviewDate: reviewDate
    )
  }
}

// MARK: - TagRecord

/// The materialized state of one ``SharedModels/Tag`` (plus a `tombstoned`
/// flag), mirroring the server's `tags` projection (DO-53).
@Table("tags") public struct TagRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public var coefficient: Double
  public var createdAt: Date
  public var tombstoned: Bool

  public init(id: UUID, name: String, coefficient: Double, createdAt: Date, tombstoned: Bool) {
    self.id = id
    self.name = name
    self.coefficient = coefficient
    self.createdAt = createdAt
    self.tombstoned = tombstoned
  }
}

extension TagRecord {
  /// The set of live (non-tombstoned) tags, in the same stable order the
  /// server materializer uses (creation time, then id).
  public static let live = TagRecord.where { !$0.tombstoned }.order { ($0.createdAt, $0.id) }

  /// Build a record from a domain ``SharedModels/Tag``.
  public init(_ tag: Tag, tombstoned: Bool = false) {
    self.init(
      id: tag.id.rawValue,
      name: tag.name,
      coefficient: tag.coefficient,
      createdAt: tag.createdAt,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/Tag`` this row materializes.
  public var tag: Tag {
    Tag(
      id: SharedUtilities.EntityID<Tag>(rawValue: id),
      name: name,
      coefficient: coefficient,
      createdAt: createdAt
    )
  }
}

// MARK: - TagMembershipRecord

/// The materialized state of one ``SharedModels/TagMembership`` link row (plus
/// a `tombstoned` flag), mirroring the server's `tag_memberships` projection
/// (DO-53). See the domain type's doc comment for why membership is its own
/// row rather than an array field on ``ActionRecord``/``TagRecord``, and for
/// the OR-set discipline every writer/reader must respect.
@Table("tagMemberships") public struct TagMembershipRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var actionID: UUID
  public var tagID: UUID
  public var createdAt: Date
  public var tombstoned: Bool

  public init(id: UUID, actionID: UUID, tagID: UUID, createdAt: Date, tombstoned: Bool) {
    self.id = id
    self.actionID = actionID
    self.tagID = tagID
    self.createdAt = createdAt
    self.tombstoned = tombstoned
  }
}

extension TagMembershipRecord {
  /// The set of live (non-tombstoned) membership rows.
  public static let live = TagMembershipRecord.where { !$0.tombstoned }

  /// Build a record from a domain ``SharedModels/TagMembership``.
  public init(_ membership: TagMembership, tombstoned: Bool = false) {
    self.init(
      id: membership.id.rawValue,
      actionID: membership.actionID.rawValue,
      tagID: membership.tagID.rawValue,
      createdAt: membership.createdAt,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/TagMembership`` this row materializes.
  public var membership: TagMembership {
    TagMembership(
      id: SharedUtilities.EntityID<TagMembership>(rawValue: id),
      actionID: SharedUtilities.EntityID<Action>(rawValue: actionID),
      tagID: SharedUtilities.EntityID<Tag>(rawValue: tagID),
      createdAt: createdAt
    )
  }
}

// MARK: - EnergyOptionRecord

/// The materialized state of one ``SharedModels/EnergyOption`` (plus a
/// `tombstoned` flag), mirroring the server's `energy_options` projection
/// (DO-52).
@Table("energyOptions") public struct EnergyOptionRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public var sortIndex: Int
  public var createdAt: Date
  public var tombstoned: Bool

  public init(id: UUID, name: String, sortIndex: Int, createdAt: Date, tombstoned: Bool) {
    self.id = id
    self.name = name
    self.sortIndex = sortIndex
    self.createdAt = createdAt
    self.tombstoned = tombstoned
  }
}

extension EnergyOptionRecord {
  /// Live (non-tombstoned) energy options in display order — ascending
  /// `sortIndex`, then `createdAt`, then `id`, mirroring
  /// ``SharedMutations/WorldState/liveEnergyOptions`` so a concurrent
  /// equal-index reorder still sorts stably.
  public static let live = EnergyOptionRecord.where { !$0.tombstoned }.order {
    ($0.sortIndex, $0.createdAt, $0.id)
  }

  /// Build a record from a domain ``SharedModels/EnergyOption``.
  public init(_ option: EnergyOption, tombstoned: Bool = false) {
    self.init(
      id: option.id.rawValue,
      name: option.name,
      sortIndex: option.sortIndex,
      createdAt: option.createdAt,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/EnergyOption`` this row materializes.
  public var energyOption: EnergyOption {
    EnergyOption(
      id: SharedUtilities.EntityID<EnergyOption>(rawValue: id),
      name: name,
      sortIndex: sortIndex,
      createdAt: createdAt
    )
  }
}

// MARK: - BlocksLinkRecord

/// The materialized state of one ``SharedModels/BlocksLink`` (plus a
/// `tombstoned` flag), mirroring the server's `blocks_links` projection
/// (DO-51). No `setFields` counterpart — see the domain type's doc comment.
@Table("blocksLinks") public struct BlocksLinkRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  @Column(as: BlocksEndpoint.JSONRepresentation.self) public var from: BlocksEndpoint
  @Column(as: BlocksEndpoint.JSONRepresentation.self) public var to: BlocksEndpoint
  public var createdAt: Date
  public var tombstoned: Bool

  public init(id: UUID, from: BlocksEndpoint, to: BlocksEndpoint, createdAt: Date, tombstoned: Bool)
  {
    self.id = id
    self.from = from
    self.to = to
    self.createdAt = createdAt
    self.tombstoned = tombstoned
  }
}

extension BlocksLinkRecord {
  /// The set of live (non-tombstoned) blocks links.
  public static let live = BlocksLinkRecord.where { !$0.tombstoned }

  /// Build a record from a domain ``SharedModels/BlocksLink``.
  public init(_ link: BlocksLink, tombstoned: Bool = false) {
    self.init(
      id: link.id.rawValue,
      from: link.from,
      to: link.to,
      createdAt: link.createdAt,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/BlocksLink`` this row materializes.
  public var link: BlocksLink {
    BlocksLink(
      id: SharedUtilities.EntityID<BlocksLink>(rawValue: id),
      from: from,
      to: to,
      createdAt: createdAt
    )
  }
}

// MARK: - RelatesToLinkRecord

/// The materialized state of one ``SharedModels/RelatesToLink`` (plus a
/// `tombstoned` flag), mirroring the server's `relates_to_links` projection
/// (DO-51). No `setFields` counterpart — see the domain type's doc comment.
@Table("relatesToLinks") public struct RelatesToLinkRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  @Column(as: RelatesToEndpoint.JSONRepresentation.self) public var from: RelatesToEndpoint
  @Column(as: RelatesToEndpoint.JSONRepresentation.self) public var to: RelatesToEndpoint
  public var createdAt: Date
  public var tombstoned: Bool

  public init(
    id: UUID,
    from: RelatesToEndpoint,
    to: RelatesToEndpoint,
    createdAt: Date,
    tombstoned: Bool
  ) {
    self.id = id
    self.from = from
    self.to = to
    self.createdAt = createdAt
    self.tombstoned = tombstoned
  }
}

extension RelatesToLinkRecord {
  /// The set of live (non-tombstoned) relates-to links.
  public static let live = RelatesToLinkRecord.where { !$0.tombstoned }

  /// Build a record from a domain ``SharedModels/RelatesToLink``.
  public init(_ link: RelatesToLink, tombstoned: Bool = false) {
    self.init(
      id: link.id.rawValue,
      from: link.from,
      to: link.to,
      createdAt: link.createdAt,
      tombstoned: tombstoned
    )
  }

  /// The domain ``SharedModels/RelatesToLink`` this row materializes.
  public var link: RelatesToLink {
    RelatesToLink(
      id: SharedUtilities.EntityID<RelatesToLink>(rawValue: id),
      from: from,
      to: to,
      createdAt: createdAt
    )
  }
}

// MARK: - PresetRecord (DO-35)

/// The materialized state of one ``ViewSpec/Preset`` (plus a `tombstoned`
/// flag), mirroring the server's `presets` projection. Tombstoned rows are
/// kept so a soft-delete is terminal, exactly as ``SharedMutations/WorldState``
/// models it.
///
/// `view` stores the whole ``ViewSpec/ViewSpec`` as one JSON column — this
/// row never decomposes it into sub-columns, matching
/// ``SharedMutations/FieldChange/presetView(_:)``'s "replace atomically"
/// semantics and the module's stable Codable wire fixtures.
@Table("presets") public struct PresetRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  @Column(as: ViewSpec.JSONRepresentation.self) public var view: ViewSpec
  public var sortIndex: Int
  public var isSeeded: Bool
  public var tombstoned: Bool

  public init(
    id: UUID,
    name: String,
    view: ViewSpec,
    sortIndex: Int,
    isSeeded: Bool,
    tombstoned: Bool
  ) {
    self.id = id
    self.name = name
    self.view = view
    self.sortIndex = sortIndex
    self.isSeeded = isSeeded
    self.tombstoned = tombstoned
  }
}

extension PresetRecord {
  /// Live presets in display order — ascending `sortIndex`, then `id`,
  /// mirroring ``SharedMutations/WorldState/livePresets``'s tie-break
  /// discipline (no `createdAt` leg: a ``ViewSpec/Preset`` carries none).
  public static let live = PresetRecord.where { !$0.tombstoned }.order { ($0.sortIndex, $0.id) }

  /// Build a record from a domain ``ViewSpec/Preset``.
  public init(_ preset: Preset, tombstoned: Bool = false) {
    self.init(
      id: preset.id.rawValue,
      name: preset.name,
      view: preset.view,
      sortIndex: preset.sortIndex,
      isSeeded: preset.isSeeded,
      tombstoned: tombstoned
    )
  }

  /// The domain ``ViewSpec/Preset`` this row materializes.
  public var preset: Preset {
    Preset(
      id: SharedUtilities.EntityID<Preset>(rawValue: id),
      name: name,
      view: view,
      sortIndex: sortIndex,
      isSeeded: isSeeded
    )
  }
}

// MARK: - CoefficientRecord

/// The materialized per-priority urgency multiplier the user set (PRD §8.2), the
/// client-side projection of the coefficient-config entity's fields.
@Table("coefficients") public struct CoefficientRecord: Identifiable, Equatable, Sendable {
  @Column(primaryKey: true) public var priority: Priority
  public var value: Double

  public var id: Priority { priority }

  public init(priority: Priority, value: Double) {
    self.priority = priority
    self.value = value
  }
}

// MARK: - CoefficientConfigRecord (DO-43)

/// The materialized term-knob half of the coefficient config (PRD §8.2/§8.3;
/// DO-43) — the per-priority half stays in ``CoefficientRecord`` (one row per
/// ``SharedModels/Priority``, unchanged since the vertical slice). This is a
/// **singleton row**, always addressed by ``SharedMutations/CoefficientConfig/entityID``:
/// every column is nullable and `nil` means "the user hasn't set this," so a
/// reader must merge against ``UrgencyEngine``'s per-term defaults itself —
/// see ``coefficientConfigSnapshot(in:)`` for the assembled, still-default-free
/// value both this table and ``CoefficientRecord`` fold into.
@Table("coefficientConfig") public struct CoefficientConfigRecord: Identifiable, Equatable, Sendable
{
  @Column(primaryKey: true) public var id: UUID
  public var dueCoefficient: Double?
  public var plannedCoefficient: Double?
  public var plannedBaseBoost: Double?
  public var plannedGrowthPerDay: Double?
  public var plannedCap: Double?
  public var triageModifierCoefficient: Double?
  public var blockingMagnitudeCoefficient: Double?

  public init(
    id: UUID = CoefficientConfig.entityID,
    dueCoefficient: Double? = nil,
    plannedCoefficient: Double? = nil,
    plannedBaseBoost: Double? = nil,
    plannedGrowthPerDay: Double? = nil,
    plannedCap: Double? = nil,
    triageModifierCoefficient: Double? = nil,
    blockingMagnitudeCoefficient: Double? = nil
  ) {
    self.id = id
    self.dueCoefficient = dueCoefficient
    self.plannedCoefficient = plannedCoefficient
    self.plannedBaseBoost = plannedBaseBoost
    self.plannedGrowthPerDay = plannedGrowthPerDay
    self.plannedCap = plannedCap
    self.triageModifierCoefficient = triageModifierCoefficient
    self.blockingMagnitudeCoefficient = blockingMagnitudeCoefficient
  }
}

extension CoefficientConfigRecord {
  /// The singleton row, keyed at the well-known id — the query descriptor a
  /// reactive `@FetchOne` call site uses, mirroring ``PullCursorRecord/singletonID``'s
  /// fixed-key convention.
  public static let current = CoefficientConfigRecord.where { $0.id.eq(CoefficientConfig.entityID) }
}

extension CoefficientConfigSnapshot {
  /// Assemble the snapshot from the client's two materialized coefficient
  /// tables — the one place that hides the per-priority/per-term-knob table
  /// split from every caller, so a reader (test, or the UrgencyEngine-wiring
  /// follow-up) reads one clean value instead of two tables. Pure: no I/O of
  /// its own, so a caller supplies whatever `@FetchAll`/`@FetchOne` (or a
  /// one-off `database.read`) already fetched.
  public init(priorityRecords: [CoefficientRecord], configRow: CoefficientConfigRecord?) {
    var priorities: [Priority: Double] = [:]
    for record in priorityRecords { priorities[record.priority] = record.value }
    self.init(
      priorityCoefficients: priorities,
      dueCoefficient: configRow?.dueCoefficient,
      plannedCoefficient: configRow?.plannedCoefficient,
      plannedBaseBoost: configRow?.plannedBaseBoost,
      plannedGrowthPerDay: configRow?.plannedGrowthPerDay,
      plannedCap: configRow?.plannedCap,
      triageModifierCoefficient: configRow?.triageModifierCoefficient,
      blockingMagnitudeCoefficient: configRow?.blockingMagnitudeCoefficient
    )
  }
}

extension DatabaseClient {
  /// Reads the whole synced coefficient config as one raw, default-free
  /// snapshot (DO-43) — the accessor the UrgencyEngine-wiring follow-up reads
  /// instead of juggling ``CoefficientRecord``/``CoefficientConfigRecord``
  /// itself, mirroring how ``ListFeature``'s `ListModel` already merges
  /// `CoefficientRecord` with `PriorityTerm.defaultCoefficients` for priority
  /// alone today. Not a reactive query — a plain synchronous read, for a
  /// call site (like scorer construction) that isn't already inside a
  /// `@FetchAll`/`@FetchOne`-observed view model.
  public static func coefficientConfigSnapshot(in db: Database) throws -> CoefficientConfigSnapshot
  {
    CoefficientConfigSnapshot(
      priorityRecords: try CoefficientRecord.all.fetchAll(db),
      configRow: try CoefficientConfigRecord.current.fetchOne(db)
    )
  }
}

// MARK: - OutboxRecord

/// One locally-minted mutation awaiting server acknowledgement (PRD §8.10,
/// optimistic offline writes). The whole ``SharedMutations/Mutation`` is stored
/// as JSON so the outbox is uniform across every operation kind; `clientTimestamp`
/// is denormalized out of the payload only to give a stable FIFO push order.
@Table("outbox") public struct OutboxRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var clientTimestamp: Date
  @Column(as: Mutation.JSONRepresentation.self) public var mutation: Mutation

  public init(id: UUID, clientTimestamp: Date, mutation: Mutation) {
    self.id = id
    self.clientTimestamp = clientTimestamp
    self.mutation = mutation
  }

  /// Enqueue a mutation into the outbox, keyed and timestamped from the mutation
  /// itself so the envelope and the row can't disagree.
  public init(_ mutation: Mutation) {
    self.init(id: mutation.id.rawValue, clientTimestamp: mutation.timestamp, mutation: mutation)
  }
}

extension OutboxRecord {
  /// Pending mutations in FIFO push order (client timestamp, then id).
  public static let pending = OutboxRecord.order { ($0.clientTimestamp, $0.id) }
}

// MARK: - PullCursorRecord

/// The single-row projection of the ``SharedMutations/PullCursor`` — how far
/// through the server-ordered log this client has durably applied (PRD §8.10).
@Table("pullCursor") public struct PullCursorRecord: Identifiable, Equatable, Sendable {
  @Column(primaryKey: true) public var id: Int
  public var lastSequence: Int?

  public init(id: Int, lastSequence: Int?) {
    self.id = id
    self.lastSequence = lastSequence
  }
}

extension PullCursorRecord {
  /// The fixed primary key of the one cursor row.
  public static let singletonID = 0
}

// MARK: - Migrations & bootstrap

/// The client SQLite schema and its migrator.
public enum WhatDoDatabase {
  /// The client store's default `Configuration`: GRDB's stock settings plus a
  /// `busy_timeout`.
  ///
  /// The DO-91 multi-writer spike opened the same on-disk store from two OS
  /// processes within milliseconds of each other and found GRDB's stock
  /// `busyMode` (`.immediateError`) returns `SQLITE_BUSY` immediately — either
  /// at `DatabasePool` open time (the losing process fails outright before it
  /// writes anything) or at essentially any subsequent write — rather than
  /// waiting out the winner's momentary lock. A `busy_timeout` (the standard
  /// fix alongside WAL, which GRDB's `DatabasePool` already forces) instead
  /// retries for up to 5 seconds; under the spike this made every
  /// cross-process write succeed with zero contention failures. Applied here,
  /// ahead of need, because cross-process writers are coming in P15 and stock
  /// GRDB is not safe for them.
  ///
  /// The accepted trade-off: a write that hits contention now blocks (for up
  /// to 5 seconds, possibly on the caller's thread — the main thread, if
  /// called from the UI) instead of failing fast. That is deliberate: the only
  /// realistic trigger today is a second writer process, which single-user
  /// v0.5 does not yet have (P15 introduces one), so this is dormant insurance
  /// rather than a live risk to UI responsiveness.
  public static var defaultConfiguration: Configuration {
    var configuration = Configuration()
    configuration.busyMode = .timeout(5)
    return configuration
  }

  /// The App Group registered for DO-89 in the Apple Developer portal and
  /// consumed here for DO-90: the client store lives in this shared container
  /// (not the app's own Application Support directory) so P14's iOS standup
  /// and the Share Extension in P15 read/write the same on-disk file with no
  /// later relocation.
  public static let appGroupIdentifier = "group.com.junebash.WhatDo"

  /// The container is unresolvable: the entitlement is missing, the App
  /// Group isn't registered on the provisioning profile the binary was
  /// signed with, or the binary isn't signed at all (a plain `swift build`
  /// executable has no group container regardless of entitlements). Thrown
  /// rather than silently falling back to a different location, since a
  /// silent location switch is exactly the kind of divergence that would
  /// later look like "my data disappeared."
  public struct AppGroupContainerUnavailable: Error {}

  /// Resolves the on-disk path for the store inside the App Group's shared
  /// container.
  public static func appGroupDatabasePath() throws -> String {
    guard
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )
    else { throw AppGroupContainerUnavailable() }
    return container.appendingPathComponent("SQLiteData.db").path
  }

  #if os(iOS)
    /// Applies iOS Data Protection to the App-Group store at `path` — the
    /// DO-100 spike's answer to "can a Share Extension write this store while
    /// the device is locked" (see `docs/design/do-100-extension-write-while-locked-spike.md`
    /// for the full writeup). `.completeUntilFirstUserAuthentication`, not
    /// `.complete`: the store must stay writable while the device is locked
    /// (that's the whole point — a future Share Extension may run with no
    /// main app in the foreground), and that class is decryptable from the
    /// first unlock after boot onward regardless of subsequent lock state.
    /// `.complete` would lock the extension out precisely when it needs to
    /// write.
    ///
    /// Sets the SAME class on the main db file **and** its `-wal`/`-shm`
    /// sidecars explicitly, not just the db file: GRDB's `DatabasePool`
    /// forces WAL mode, and the sidecar files it creates are independent
    /// files that do NOT inherit an explicitly-set protection class from the
    /// main file. Skipping that step would leave the sidecars — which hold
    /// live, not-yet-checkpointed row data — at whatever the ambient default
    /// protection class happens to be, silently, rather than the class this
    /// store actually requires.
    ///
    /// Call at every App-Group bootstrap (idempotent — re-setting an
    /// already-correct attribute is a cheap no-op), not just once ever:
    /// whichever process bootstraps the store *first* — today always the
    /// macOS/iOS app, eventually possibly the Share Extension itself before
    /// the app has ever launched — must land the correct class, and there is
    /// no single "install" moment to hang this off of instead. A path that
    /// doesn't exist yet (the very first bootstrap in a process, before
    /// `DatabasePool` has created the sidecars) is silently skipped rather
    /// than treated as an error; the next bootstrap call converges it.
    public static func protectAppGroupStore(at path: String) throws {
      let attributes: [FileAttributeKey: Any] = [
        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
      ]
      for candidate in [path, path + "-wal", path + "-shm"] {
        guard FileManager.default.fileExists(atPath: candidate) else { continue }
        try FileManager.default.setAttributes(attributes, ofItemAtPath: candidate)
      }
    }
  #endif

  /// Open + migrate the App-Group store and return the writer **without**
  /// installing it as ``Dependencies/DependencyValues/defaultDatabase`` (DO-117).
  ///
  /// This is the step that can transiently stall for seconds on a first launch:
  /// resolving the App-Group container URL and the SQLite `open()` syscall both
  /// go through the OS's App-Group/TCC provisioning path (`containermanagerd`),
  /// which parks the calling thread in `guarded_open_np` until the user approves
  /// the container-access pane — a stall `busy_timeout` cannot bound, because it
  /// happens *before* SQLite's locking layer is ever reached. It is factored out
  /// here as a pure "resolve" that touches no global dependency state, so the app
  /// shell can run it off the main thread under a timeout (see
  /// ``AppFeature/AppBootstrapModel``) and install the result only once it
  /// actually resolves — rather than blocking `App.init` before the window even
  /// exists (the DO-117 windowless-hang).
  ///
  /// Uses ``defaultConfiguration`` and `eraseDatabaseOnSchemaChange: false` for
  /// the identical reasons ``AppFeature/bootstrapLiveApp(baseURL:)`` does — that
  /// method is now just this open plus installing the writer and a live
  /// ``ApiClient`` — see its doc for the DO-120 erase rationale.
  public static func openAppGroupStore() throws -> any DatabaseWriter {
    let path = try appGroupDatabasePath()
    let database = try SQLiteData.defaultDatabase(path: path, configuration: defaultConfiguration)
    try migrator(eraseDatabaseOnSchemaChange: false).migrate(database)
    #if os(iOS)
      try protectAppGroupStore(at: path)
    #endif
    return database
  }

  /// A ``DatabaseMigrator`` that creates the client schema. Migrations are
  /// append-only; in DEBUG the database is by default erased when the schema
  /// changes so local iteration never fights a stale store.
  ///
  /// - Parameter eraseDatabaseOnSchemaChange: Whether the DEBUG convenience
  ///   erase applies at all (still a no-op in RELEASE regardless of this
  ///   value). Defaults to `true`, matching the historical behavior every
  ///   caller except the live app's App-Group bootstrap wants: previews and
  ///   tests each open a fresh temp file, so there is never a prior schema to
  ///   diverge from and this flag never actually erases anything for them.
  ///   The App-Group store is the one exception — it is the single persistent
  ///   store shared by *every* DEBUG build on the machine regardless of which
  ///   branch or worktree produced it (DO-90), so a stale or ahead-of-main
  ///   build opening it sees migrations it doesn't recognize and, with this
  ///   flag on, GRDB's `hasSchemaChanges` erases the whole store before a
  ///   human ever sees a prompt (DO-120). ``AppFeature/bootstrapLiveApp(baseURL:)``
  ///   passes `false` for exactly that reason — see its doc comment.
  public static func migrator(eraseDatabaseOnSchemaChange: Bool = true) -> DatabaseMigrator {
    var migrator = DatabaseMigrator()
    #if DEBUG
      migrator.eraseDatabaseOnSchemaChange = eraseDatabaseOnSchemaChange
    #endif
    migrator.registerMigration("Create actions, coefficients, outbox, pullCursor") { db in
      try #sql(
        """
        CREATE TABLE "actions" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "title" TEXT NOT NULL,
          "status" TEXT NOT NULL,
          "priority" TEXT NOT NULL,
          "parent" TEXT,
          "dueDate" TEXT,
          "deferDate" TEXT,
          "plannedDate" TEXT,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)

      try #sql(
        """
        CREATE TABLE "coefficients" (
          "priority" TEXT PRIMARY KEY NOT NULL,
          "value" REAL NOT NULL
        ) STRICT
        """
      ).execute(db)

      try #sql(
        """
        CREATE TABLE "outbox" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "clientTimestamp" TEXT NOT NULL,
          "mutation" TEXT NOT NULL
        ) STRICT
        """
      ).execute(db)

      try #sql(
        """
        CREATE TABLE "pullCursor" (
          "id" INTEGER PRIMARY KEY NOT NULL,
          "lastSequence" INTEGER
        ) STRICT
        """
      ).execute(db)
    }
    // Appended for the P5 domain expansion (projects & areas as full entities);
    // migrations are append-only, so the original creation migration above is
    // never edited.
    migrator.registerMigration("Create projects, areas") { db in
      try #sql(
        """
        CREATE TABLE "projects" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "title" TEXT NOT NULL,
          "status" TEXT NOT NULL,
          "parent" TEXT,
          "dueDate" TEXT,
          "deferDate" TEXT,
          "plannedDate" TEXT,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)

      try #sql(
        """
        CREATE TABLE "areas" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "title" TEXT NOT NULL,
          "status" TEXT NOT NULL,
          "parent" TEXT,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)
    }
    // Appended for DO-83; migrations are append-only, so the two migrations
    // above are never edited.
    migrator.registerMigration("Add timeAvailable to actions") { db in
      try #sql(#"ALTER TABLE "actions" ADD COLUMN "timeAvailable" INTEGER"#).execute(db)
    }
    // Appended for DO-85.
    migrator.registerMigration("Add urgencyCoefficient to projects and areas") { db in
      try #sql(#"ALTER TABLE "projects" ADD COLUMN "urgencyCoefficient" REAL"#).execute(db)
      try #sql(#"ALTER TABLE "areas" ADD COLUMN "urgencyCoefficient" REAL"#).execute(db)
    }
    // Appended for DO-27 (per-node review checklist, frequency, next-review
    // date on projects and areas). The checklist is a JSON array column with a
    // `'[]'` default so existing rows read back as an empty checklist rather
    // than NULL; frequency and next-review date are nullable (no cadence / not
    // scheduled).
    migrator.registerMigration("Add review fields to projects and areas") { db in
      try #sql(#"ALTER TABLE "projects" ADD COLUMN "reviewChecklist" TEXT NOT NULL DEFAULT '[]'"#)
        .execute(db)
      try #sql(#"ALTER TABLE "projects" ADD COLUMN "reviewFrequency" TEXT"#).execute(db)
      try #sql(#"ALTER TABLE "projects" ADD COLUMN "reviewDate" TEXT"#).execute(db)
      try #sql(#"ALTER TABLE "areas" ADD COLUMN "reviewChecklist" TEXT NOT NULL DEFAULT '[]'"#)
        .execute(db)
      try #sql(#"ALTER TABLE "areas" ADD COLUMN "reviewFrequency" TEXT"#).execute(db)
      try #sql(#"ALTER TABLE "areas" ADD COLUMN "reviewDate" TEXT"#).execute(db)
    }
    // Appended for DO-53 (tags + action↔tag membership link rows).
    migrator.registerMigration("Create tags, tagMemberships") { db in
      try #sql(
        """
        CREATE TABLE "tags" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "name" TEXT NOT NULL,
          "coefficient" REAL NOT NULL,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)

      try #sql(
        """
        CREATE TABLE "tagMemberships" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "actionID" TEXT NOT NULL,
          "tagID" TEXT NOT NULL,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)
    }
    // Appended for DO-52 (energy option set + `energy` reference on actions).
    migrator.registerMigration("Create energyOptions, add energy to actions") { db in
      try #sql(
        """
        CREATE TABLE "energyOptions" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "name" TEXT NOT NULL,
          "sortIndex" INTEGER NOT NULL,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)

      try #sql(#"ALTER TABLE "actions" ADD COLUMN "energy" TEXT"#).execute(db)
    }
    // Appended for DO-51 (blocks & relates-to relationship links).
    migrator.registerMigration("Create blocksLinks, relatesToLinks") { db in
      try #sql(
        """
        CREATE TABLE "blocksLinks" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "from" TEXT NOT NULL,
          "to" TEXT NOT NULL,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)

      try #sql(
        """
        CREATE TABLE "relatesToLinks" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "from" TEXT NOT NULL,
          "to" TEXT NOT NULL,
          "createdAt" TEXT NOT NULL,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)
    }
    // Appended for DO-43 (coefficient-config term knobs beyond per-priority).
    migrator.registerMigration("Create coefficientConfig") { db in
      try #sql(
        """
        CREATE TABLE "coefficientConfig" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "dueCoefficient" REAL,
          "plannedCoefficient" REAL,
          "plannedBaseBoost" REAL,
          "plannedGrowthPerDay" REAL,
          "plannedCap" REAL,
          "triageModifierCoefficient" REAL,
          "blockingMagnitudeCoefficient" REAL
        ) STRICT
        """
      ).execute(db)
    }
    // Appended for DO-35 (saveable presets).
    migrator.registerMigration("Create presets") { db in
      try #sql(
        """
        CREATE TABLE "presets" (
          "id" TEXT PRIMARY KEY NOT NULL,
          "name" TEXT NOT NULL,
          "view" TEXT NOT NULL,
          "sortIndex" INTEGER NOT NULL,
          "isSeeded" INTEGER NOT NULL DEFAULT 0,
          "tombstoned" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
      ).execute(db)
    }
    return migrator
  }
}

extension DependencyValues {
  /// Open the client database — on disk, always (Application Support in a live
  /// context, a temp file under tests/previews; ``SQLiteData/defaultDatabase``
  /// never opens an in-memory store) — run migrations, and install it as
  /// ``defaultDatabase``. Call once at the app entry point via
  /// `prepareDependencies`, and in test suite traits.
  ///
  /// `path` defaults to the same behavior as
  /// ``SQLiteData/defaultDatabase(path:configuration:)`` (Application Support
  /// in a live context, a temp file under tests/previews) — every existing
  /// call site is unaffected. `configuration` defaults to
  /// ``WhatDoDatabase/defaultConfiguration`` (WAL + a busy_timeout; see its
  /// doc for why). Both parameters exist so a caller can pin the store to an
  /// explicit location and/or override its lock behavior: the multi-writer
  /// spike (DO-91) opens the same on-disk path from two processes under both a
  /// stock and a hardened `Configuration` to compare them, and the App-Group
  /// store move (DO-90, P6) needs the explicit-path seam.
  ///
  /// `eraseDatabaseOnSchemaChangeInDebug` forwards to
  /// ``WhatDoDatabase/migrator(eraseDatabaseOnSchemaChange:)`` — see that
  /// doc for why it defaults to `true` here but must be `false` for the
  /// App-Group path (DO-120).
  public mutating func bootstrapDatabase(
    path: String? = nil,
    configuration: Configuration = WhatDoDatabase.defaultConfiguration,
    eraseDatabaseOnSchemaChangeInDebug: Bool = true
  ) throws {
    let database = try SQLiteData.defaultDatabase(path: path, configuration: configuration)
    try WhatDoDatabase.migrator(eraseDatabaseOnSchemaChange: eraseDatabaseOnSchemaChangeInDebug)
      .migrate(database)
    defaultDatabase = database
  }
}
