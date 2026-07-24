import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import ServerDatabase
import SharedModels
import SharedMutations
import SharedUtilities
import Testing
import ViewSpec

@testable import DatabaseClient

@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct DatabaseClientTests {
  @Dependency(\.databaseClient) var databaseClient
  @Dependency(\.defaultDatabase) var database

  // MARK: Done-when acceptance

  @Test("The list UI can observe actions reactively") func observesActionsReactively() async throws
  {
    @FetchAll(ActionRecord.live) var records: [ActionRecord]

    #expect(records.isEmpty)

    let action = Action(title: "Water the plants")
    try databaseClient.enqueue(.create(action))
    try await $records.load()

    #expect(records.map(\.action) == [action])
  }

  @Test("A local mutation lands in both the materialized table and the outbox")
  func localMutationLandsInBothTables() async throws {
    let action = Action(title: "Buy milk")
    try databaseClient.enqueue(.create(action))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])

    let pending = try databaseClient.pendingMutations()
    #expect(pending.count == 1)
    #expect(pending.first?.entityID == action.id.rawValue)
    #expect(pending.first?.operation == .createAction(action))
  }

  // MARK: Materialization semantics

  @Test("setFields overwrites a materialized action field and still queues the mutation")
  func setFieldsUpdatesMaterializedField() async throws {
    let action = Action(title: "Draft")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.setActionFields(action.id, [.title("Final"), .priority(.high)]))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.count == 1)
    #expect(materialized.first?.title == "Final")
    #expect(materialized.first?.priority == .high)
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  // MARK: Scalar dates (DO-84)

  // The date fields (dueDate/deferDate/plannedDate) round-trip through the
  // reference `WorldState` fold already (`SharedMutationsTests`); these two
  // tests close the one layer that wasn't separately covered — the real
  // SQLite fold (`ActionRecord`/`ProjectRecord` columns, `#bind`-ed date
  // writes) — so a GRDB column-mapping regression on these fields would be
  // caught here rather than only surfacing against a live server.

  @Test("setFields writes all three action dates through the SQLite fold")
  func setFieldsUpdatesMaterializedActionDates() async throws {
    let action = Action(title: "Ship it")
    let due = Date(timeIntervalSince1970: 1_700_100_000)
    let deferredAt = Date(timeIntervalSince1970: 1_700_000_000)
    let planned = Date(timeIntervalSince1970: 1_700_050_000)
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(
      .setActionFields(action.id, [.dueDate(due), .deferDate(deferredAt), .plannedDate(planned)])
    )

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.first?.dueDate == due)
    #expect(materialized.first?.deferDate == deferredAt)
    #expect(materialized.first?.plannedDate == planned)

    // Clearing a date back to nil round-trips too, not just setting one.
    try databaseClient.enqueue(.setActionFields(action.id, [.deferDate(nil)]))
    let cleared = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(cleared.first?.deferDate == nil)
    #expect(cleared.first?.dueDate == due)
  }

  // MARK: Scalar timeAvailable (DO-83)

  @Test("setFields writes and clears timeAvailable through the SQLite fold")
  func setFieldsUpdatesMaterializedTimeAvailable() async throws {
    let action = Action(title: "Estimate me")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.setActionFields(action.id, [.timeAvailable(1_800)]))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.first?.timeAvailable == 1_800)

    try databaseClient.enqueue(.setActionFields(action.id, [.timeAvailable(nil)]))
    let cleared = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(cleared.first?.timeAvailable == nil)
  }

  @Test("delete tombstones the action so it drops out of the live projection")
  func deleteTombstonesAction() async throws {
    let action = Action(title: "Temporary")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.deleteAction(action.id))

    let live = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(live.isEmpty)

    // The row is retained (tombstoned) so a re-create is ignored — a tombstone is
    // terminal, mirroring WorldState.
    try databaseClient.enqueue(.create(action))
    let stillGone = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(stillGone.isEmpty)
  }

  // MARK: Delete-before-create is terminal (FU-06)

  // The optimistic client path tolerates a delete for a not-yet-synced id, so a
  // `[delete X, create X]` sequence takes the tombstone-then-create branch. The
  // tombstone must be terminal (matching WorldState), i.e. record a dead row even
  // though X was never created locally, so the later create is ignored. Before
  // the fix the delete's `UPDATE … WHERE id` matched nothing and the create
  // resurrected X.

  @Test("delete of a not-yet-created action is terminal: a later create is ignored")
  func deleteBeforeCreateActionIsTerminal() async throws {
    let action = Action(title: "Never was")
    // Delete an id that was never created locally — enqueue accepts it (existence
    // stays the server's call), then a create for the same id.
    try databaseClient.enqueue(.deleteAction(action.id))
    try databaseClient.enqueue(.create(action))

    let live = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
    let row = try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    #expect(row?.tombstoned == true)
  }

  @Test("delete of a not-yet-created project is terminal: a later create is ignored")
  func deleteBeforeCreateProjectIsTerminal() async throws {
    let project = Project(title: "Never was")
    try databaseClient.enqueue(.deleteProject(project.id))
    try databaseClient.enqueue(.create(project))

    let live = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
    let row = try await database.read { try ProjectRecord.find(project.id.rawValue).fetchOne($0) }
    #expect(row?.tombstoned == true)
  }

  @Test("delete of a not-yet-created area is terminal: a later create is ignored")
  func deleteBeforeCreateAreaIsTerminal() async throws {
    let area = Area(title: "Never was")
    try databaseClient.enqueue(.deleteArea(area.id))
    try databaseClient.enqueue(.create(area))

    let live = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
    let row = try await database.read { try AreaRecord.find(area.id.rawValue).fetchOne($0) }
    #expect(row?.tombstoned == true)
  }

  @Test("setCoefficient materializes into the coefficients table") func setCoefficientMaterializes()
    async throws
  {
    try databaseClient.enqueue(.setCoefficient(.high, to: 2.5))
    try databaseClient.enqueue(.setCoefficient(.high, to: 3.0))
    try databaseClient.enqueue(.setCoefficient(.low, to: 0.5))

    let coefficients = try await database.read {
      try CoefficientRecord.order(by: \.priority).fetchAll($0)
    }
    #expect(
      coefficients == [
        CoefficientRecord(priority: .high, value: 3.0),
        CoefficientRecord(priority: .low, value: 0.5),
      ]
    )
  }

  // MARK: Coefficient-config term knobs (DO-43)

  @Test("Setting one term knob never clobbers an already-set sibling knob")
  func coefficientConfigKnobsDoNotClobberEachOther() async throws {
    // Regression for the singleton-row trap: a naive full-row upsert on each
    // field write would silently reset every other already-set knob back to
    // nil. Two separate mutations, each touching one different knob — both
    // must survive.
    try databaseClient.enqueue(.setCoefficientConfigFields([.dueCoefficient(0.5)]))
    try databaseClient.enqueue(.setCoefficientConfigFields([.plannedCap(10.0)]))

    let row = try await database.read { try CoefficientConfigRecord.current.fetchOne($0) }
    #expect(row?.dueCoefficient == 0.5)
    #expect(row?.plannedCap == 10.0)
  }

  @Test("Every DO-43 term knob materializes into the singleton coefficientConfig row")
  func coefficientConfigKnobsMaterialize() async throws {
    try databaseClient.enqueue(
      .setCoefficientConfigFields([
        .dueCoefficient(0.5), .plannedCoefficient(1.0), .plannedBaseBoost(3.0),
        .plannedGrowthPerDay(0.5), .plannedCap(10.0), .triageModifierCoefficient(8.0),
        .blockingMagnitudeCoefficient(2.0),
      ])
    )

    let row = try await database.read { try CoefficientConfigRecord.current.fetchOne($0) }
    #expect(
      row
        == CoefficientConfigRecord(
          dueCoefficient: 0.5,
          plannedCoefficient: 1.0,
          plannedBaseBoost: 3.0,
          plannedGrowthPerDay: 0.5,
          plannedCap: 10.0,
          triageModifierCoefficient: 8.0,
          blockingMagnitudeCoefficient: 2.0
        )
    )
  }

  @Test("An overwritten term knob still reads back the latest value")
  func coefficientConfigKnobOverwrite() async throws {
    try databaseClient.enqueue(.setCoefficientConfigFields([.dueCoefficient(0.5)]))
    try databaseClient.enqueue(.setCoefficientConfigFields([.dueCoefficient(0.75)]))

    let row = try await database.read { try CoefficientConfigRecord.current.fetchOne($0) }
    #expect(row?.dueCoefficient == 0.75)
  }

  @Test(
    "DO-123: writing nil for a priority coefficient deletes its row, restoring the unset (row-absent) state"
  ) func setCoefficientNilDeletesRow() async throws {
    try databaseClient.enqueue(.setCoefficient(.high, to: 2.5))
    try databaseClient.enqueue(.setCoefficientConfigFields([.coefficient(.high, nil)]))

    let coefficients = try await database.read { try CoefficientRecord.all.fetchAll($0) }
    #expect(coefficients.isEmpty)
  }

  @Test(
    "DO-123: a nil term-knob write clears its column to NULL without disturbing an already-set sibling"
  ) func coefficientConfigKnobResetToNilClearsColumn() async throws {
    try databaseClient.enqueue(
      .setCoefficientConfigFields([.dueCoefficient(0.5), .plannedCap(10.0)])
    )
    try databaseClient.enqueue(.setCoefficientConfigFields([.dueCoefficient(nil)]))

    let row = try await database.read { try CoefficientConfigRecord.current.fetchOne($0) }
    #expect(row?.dueCoefficient == nil)
    #expect(row?.plannedCap == 10.0)
  }

  @Test(
    "coefficientConfigSnapshot assembles the two materialized coefficient tables into one value"
  ) func coefficientConfigSnapshotAssembly() async throws {
    try databaseClient.enqueue(.setCoefficient(.high, to: 2.5))
    try databaseClient.enqueue(.setCoefficientConfigFields([.dueCoefficient(0.5)]))

    let snapshot = try await database.read { try DatabaseClient.coefficientConfigSnapshot(in: $0) }
    #expect(snapshot.priorityCoefficients[.high] == 2.5)
    #expect(snapshot.dueCoefficient == 0.5)
    #expect(snapshot.plannedCap == nil)
  }

  // MARK: Tags & tag membership (DO-53)

  @Test("Tag create/setFields/delete round-trips through the SQLite fold")
  func tagLifecycleFoldsThroughSQLite() async throws {
    let tag = Tag(name: "@errands")
    try databaseClient.enqueue(.create(tag))
    try databaseClient.enqueue(
      .setTagFields(tag.id, [.tagName("@errands!"), .tagCoefficient(1.5)])
    )

    let live = try await database.read { try TagRecord.live.fetchAll($0) }
    #expect(live.count == 1)
    #expect(live.first?.name == "@errands!")
    #expect(live.first?.coefficient == 1.5)

    try databaseClient.enqueue(.deleteTag(tag.id))
    let afterDelete = try await database.read { try TagRecord.live.fetchAll($0) }
    #expect(afterDelete.isEmpty)
  }

  @Test("delete of a not-yet-created tag is terminal: a later create is ignored")
  func deleteBeforeCreateTagIsTerminal() async throws {
    let tag = Tag(name: "Never was")
    try databaseClient.enqueue(.deleteTag(tag.id))
    try databaseClient.enqueue(.create(tag))

    let live = try await database.read { try TagRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
    let row = try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    #expect(row?.tombstoned == true)
  }

  @Test("Tagging then untagging an action folds create/delete link rows through SQLite")
  func tagMembershipFoldsThroughSQLite() async throws {
    let action = Action(title: "Renew passport")
    let tag = Tag(name: "@errands")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.create(tag))
    let membership = TagMembership(actionID: action.id, tagID: tag.id)
    try databaseClient.enqueue(.create(membership))

    let live = try await database.read { try TagMembershipRecord.live.fetchAll($0) }
    #expect(live.map(\.membership) == [membership])

    try databaseClient.enqueue(.deleteTagMembership(membership.id))
    let afterUntag = try await database.read { try TagMembershipRecord.live.fetchAll($0) }
    #expect(afterUntag.isEmpty)
  }

  /// The client-side half of DO-53's concurrent-reconciliation requirement:
  /// two independently-minted membership rows for the same (action, tag) pair
  /// (the shape a real cross-device sync leaves behind, see
  /// ``SharedMutations/WorldState``'s equivalent pure-fold test) both survive
  /// in the SQLite projection, and deleting each by its own id fully clears
  /// the pair — proving the SQLite fold agrees with the reference fold, not
  /// just that *a* delete happened.
  @Test("Two independently-minted membership rows for the same pair both survive and both delete")
  func concurrentTagMembershipRowsBothPersistAndBothDelete() async throws {
    let action = Action(title: "Renew passport")
    let tag = Tag(name: "@errands")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.create(tag))
    let first = TagMembership(actionID: action.id, tagID: tag.id)
    let second = TagMembership(actionID: action.id, tagID: tag.id)
    try databaseClient.enqueue(.create(first))
    try databaseClient.enqueue(.create(second))

    let live = try await database.read { try TagMembershipRecord.live.fetchAll($0) }
    #expect(Set(live.map(\.id)) == [first.id.rawValue, second.id.rawValue])

    try databaseClient.enqueue(.deleteTagMembership(first.id))
    try databaseClient.enqueue(.deleteTagMembership(second.id))
    let afterBothDeletes = try await database.read { try TagMembershipRecord.live.fetchAll($0) }
    #expect(afterBothDeletes.isEmpty)
  }

  // MARK: Energy options & the action energy reference (DO-52)

  @Test(
    "EnergyOption create/setFields (rename + reorder)/delete round-trips through the SQLite fold"
  ) func energyOptionLifecycleFoldsThroughSQLite() async throws {
    let option = EnergyOption(name: "High", sortIndex: 0)
    try databaseClient.enqueue(.create(option))
    try databaseClient.enqueue(
      .setEnergyOptionFields(option.id, [.energyOptionName("Peak"), .energyOptionSortIndex(2)])
    )

    let live = try await database.read { try EnergyOptionRecord.live.fetchAll($0) }
    #expect(live.count == 1)
    #expect(live.first?.name == "Peak")
    #expect(live.first?.sortIndex == 2)

    try databaseClient.enqueue(.deleteEnergyOption(option.id))
    let afterDelete = try await database.read { try EnergyOptionRecord.live.fetchAll($0) }
    #expect(afterDelete.isEmpty)
  }

  @Test("delete of a not-yet-created energy option is terminal: a later create is ignored")
  func deleteBeforeCreateEnergyOptionIsTerminal() async throws {
    let option = EnergyOption(name: "Never was", sortIndex: 0)
    try databaseClient.enqueue(.deleteEnergyOption(option.id))
    try databaseClient.enqueue(.create(option))

    let live = try await database.read { try EnergyOptionRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
    let row = try await database.read {
      try EnergyOptionRecord.find(option.id.rawValue).fetchOne($0)
    }
    #expect(row?.tombstoned == true)
  }

  @Test("EnergyOptionRecord.live reads back in sortIndex order after a reorder")
  func energyOptionLiveOrdersBySortIndex() async throws {
    let high = EnergyOption(name: "High", sortIndex: 0)
    let medium = EnergyOption(name: "Medium", sortIndex: 1)
    let low = EnergyOption(name: "Low", sortIndex: 2)
    try databaseClient.enqueue(.create(high))
    try databaseClient.enqueue(.create(medium))
    try databaseClient.enqueue(.create(low))

    // Swap High and Low to the ends of the order via a reorder — the read
    // must reflect the new sortIndex values, not creation order.
    try databaseClient.enqueue(.setEnergyOptionFields(high.id, [.energyOptionSortIndex(2)]))
    try databaseClient.enqueue(.setEnergyOptionFields(low.id, [.energyOptionSortIndex(0)]))

    let live = try await database.read { try EnergyOptionRecord.live.fetchAll($0) }
    #expect(live.map(\.name) == ["Low", "Medium", "High"])
  }

  @Test("setFields writes and clears an action's energy reference through the SQLite fold")
  func setFieldsUpdatesMaterializedActionEnergy() async throws {
    let option = EnergyOption(name: "High", sortIndex: 0)
    let action = Action(title: "Deep work")
    try databaseClient.enqueue(.create(option))
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.setActionFields(action.id, [.energy(option.id)]))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.first?.energy == option.id.rawValue)

    try databaseClient.enqueue(.setActionFields(action.id, [.energy(nil)]))
    let cleared = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(cleared.first?.energy == nil)
  }

  // MARK: Presets (DO-35)

  @Test("Preset create/setFields/delete round-trips through the SQLite fold")
  func presetLifecycleFoldsThroughSQLite() async throws {
    let preset = Preset(name: "Today", view: .today, sortIndex: 0, isSeeded: true)
    let newView = ViewSpec(includeInbox: false)
    try databaseClient.enqueue(.create(preset))
    try databaseClient.enqueue(
      .setPresetFields(
        preset.id,
        [.presetName("Today!"), .presetView(newView), .presetSortIndex(5)]
      )
    )

    let live = try await database.read { try PresetRecord.live.fetchAll($0) }
    #expect(live.count == 1)
    #expect(live.first?.name == "Today!")
    #expect(live.first?.view == newView)
    #expect(live.first?.sortIndex == 5)
    #expect(live.first?.isSeeded == true)

    try databaseClient.enqueue(.deletePreset(preset.id))
    let afterDelete = try await database.read { try PresetRecord.live.fetchAll($0) }
    #expect(afterDelete.isEmpty)
  }

  @Test(
    """
    DO-114: a duplicate default create for a live preset id no-ops through the SQLite fold, \
    keeping a rename
    """
  ) func createOnLivePresetIsNoOpThroughSQLite() async throws {
    let shippedDefault = Preset(name: "Today", view: .today, sortIndex: 0, isSeeded: true)
    try databaseClient.enqueue(.create(shippedDefault))
    try databaseClient.enqueue(.setPresetFields(shippedDefault.id, [.presetName("My Today")]))

    // A second create at the same well-known id — the offline-seed race — must
    // fold as a no-op (first-create-wins), leaving the rename intact rather
    // than resetting the row to the shipped default. This is the client-fold
    // half of the DO-114 fix, mirroring WorldState and the Postgres store.
    let duplicate = Preset(
      id: shippedDefault.id,
      name: "Today",
      view: .today,
      sortIndex: 0,
      isSeeded: true
    )
    try databaseClient.enqueue(.create(duplicate))

    let live = try await database.read { try PresetRecord.live.fetchAll($0) }
    #expect(live.count == 1)
    #expect(live.first?.name == "My Today")
  }

  @Test("delete of a not-yet-created preset is terminal: a later create is ignored")
  func deleteBeforeCreatePresetIsTerminal() async throws {
    let preset = Preset(name: "Never was", view: ViewSpec(), sortIndex: 0)
    try databaseClient.enqueue(.deletePreset(preset.id))
    try databaseClient.enqueue(.create(preset))

    let live = try await database.read { try PresetRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
    let row = try await database.read { try PresetRecord.find(preset.id.rawValue).fetchOne($0) }
    #expect(row?.tombstoned == true)
  }

  @Test("PresetRecord.live reads back in sortIndex order after a reorder")
  func presetRecordOrdersBySortIndex() async throws {
    let first = Preset(name: "First", view: ViewSpec(), sortIndex: 0)
    let second = Preset(name: "Second", view: ViewSpec(), sortIndex: 1)
    try databaseClient.enqueue(.create(first))
    try databaseClient.enqueue(.create(second))
    try databaseClient.enqueue(.setPresetFields(first.id, [.presetSortIndex(2)]))

    let live = try await database.read { try PresetRecord.live.fetchAll($0) }
    #expect(live.map(\.name) == ["Second", "First"])
  }

  // MARK: Relationship links: blocks & relates-to (DO-51)

  @Test(
    "BlocksLink create/delete round-trips through the SQLite fold as a link row, never an array"
  ) func blocksLinkFoldsThroughSQLite() async throws {
    let blocker = Project(title: "Ship v1")
    let blocked = Action(title: "Write the launch email")
    try databaseClient.enqueue(.create(blocker))
    try databaseClient.enqueue(.create(blocked))
    let link = BlocksLink(from: .project(blocker.id), to: .action(blocked.id))
    try databaseClient.enqueue(.create(link))

    let live = try await database.read { try BlocksLinkRecord.live.fetchAll($0) }
    #expect(live.map(\.link) == [link])

    try databaseClient.enqueue(.deleteBlocksLink(link.id))
    let afterDelete = try await database.read { try BlocksLinkRecord.live.fetchAll($0) }
    #expect(afterDelete.isEmpty)
  }

  @Test("RelatesToLink create/delete round-trips through the SQLite fold")
  func relatesToLinkFoldsThroughSQLite() async throws {
    let area = Area(title: "Health")
    let project = Project(title: "Marathon training")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(.create(project))
    let link = RelatesToLink(from: .area(area.id), to: .project(project.id))
    try databaseClient.enqueue(.create(link))

    let live = try await database.read { try RelatesToLinkRecord.live.fetchAll($0) }
    #expect(live.map(\.link) == [link])

    try databaseClient.enqueue(.deleteRelatesToLink(link.id))
    let afterDelete = try await database.read { try RelatesToLinkRecord.live.fetchAll($0) }
    #expect(afterDelete.isEmpty)
  }

  @Test("delete of a not-yet-created blocks link is terminal: a later create is ignored")
  func deleteBeforeCreateBlocksLinkIsTerminal() async throws {
    let link = BlocksLink(
      from: .project(Project(title: "x").id),
      to: .action(Action(title: "y").id)
    )
    try databaseClient.enqueue(.deleteBlocksLink(link.id))
    try databaseClient.enqueue(.create(link))

    let live = try await database.read { try BlocksLinkRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
    let row = try await database.read { try BlocksLinkRecord.find(link.id.rawValue).fetchOne($0) }
    #expect(row?.tombstoned == true)
  }

  // MARK: Containment (§8.1/§8.4, JB-276)

  @Test("enqueue refuses a parentless non-Triage create and applies nothing")
  func enqueueRejectsOrphanCreate() async throws {
    let orphan = Action(title: "Floating", status: .toDo)
    #expect(throws: DatabaseClientError.rejected(.missingParent)) {
      try databaseClient.enqueue(.create(orphan))
    }

    // Neither the materialized table nor the outbox was touched.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.isEmpty)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("enqueue refuses promoting a parentless Triage action out of Triage")
  func enqueueRejectsOrphanPromotion() async throws {
    // A bare capture (Triage, parentless) is accepted.
    let action = Action(title: "Captured")
    try databaseClient.enqueue(.create(action))

    // Moving it to To Do without also giving it a parent breaks containment.
    #expect(throws: DatabaseClientError.rejected(.missingParent)) {
      try databaseClient.enqueue(.setActionFields(action.id, [.status(.toDo)]))
    }
    // The optimistic To Do write was refused; the action stays as captured.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])
    #expect(try databaseClient.pendingMutations().count == 1)

    // The same promotion carrying a parent is accepted.
    try databaseClient.enqueue(
      .setActionFields(
        action.id,
        [.status(.toDo), .parent(.area(EntityID<Area>(rawValue: UUID())))]
      )
    )
    let promoted = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(promoted.first?.status == .toDo)
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("enqueue refuses a batch that writes the same field twice (FU-11)")
  func enqueueRejectsDuplicateFieldWrite() async throws {
    // The client runs the same well-formedness pass as the server, so a batch
    // carrying two writes to one field is refused up front — never applied
    // locally, never enqueued.
    let project = Project(title: "Original")
    try databaseClient.enqueue(.create(project))

    #expect(throws: DatabaseClientError.rejected(.malformedOperation)) {
      try databaseClient.enqueue(
        .setProjectFields(project.id, [.projectTitle("first"), .projectTitle("second")])
      )
    }
    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first?.title == "Original")
    #expect(try databaseClient.pendingMutations().count == 1)
  }

  // MARK: Containment cycles (§8.1/§8.10, JB-277)

  @Test("enqueue refuses a project set as its own parent") func enqueueRejectsSelfParent()
    async throws
  {
    let project = Project(title: "Loopy")
    try databaseClient.enqueue(.create(project))

    #expect(throws: DatabaseClientError.rejected(.cycle)) {
      try databaseClient.enqueue(
        .setProjectFields(project.id, [.projectParent(.project(project.id))])
      )
    }
    // The optimistic self-parent write was refused; the project stays
    // top-level.
    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first?.parent == nil)
    #expect(try databaseClient.pendingMutations().count == 1)
  }

  @Test("enqueue refuses a deep reparent that would close a containment loop")
  func enqueueRejectsDeepCycle() async throws {
    // A -> B -> C: B's parent is A, C's parent is B.
    let projectA = Project(title: "A")
    let projectB = Project(title: "B", parent: .project(projectA.id))
    let projectC = Project(title: "C", parent: .project(projectB.id))
    try databaseClient.enqueue(.create(projectA))
    try databaseClient.enqueue(.create(projectB))
    try databaseClient.enqueue(.create(projectC))

    // Reparenting A under C would close the loop A -> B -> C -> A.
    #expect(throws: DatabaseClientError.rejected(.cycle)) {
      try databaseClient.enqueue(
        .setProjectFields(projectA.id, [.projectParent(.project(projectC.id))])
      )
    }
    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first { $0.id == projectA.id.rawValue }?.parent == nil)

    // A legal reparent elsewhere in the same graph — moving A under an
    // unrelated, freshly-created area — is accepted.
    let area = Area(title: "Somewhere else")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(.setProjectFields(projectA.id, [.projectParent(.area(area.id))]))
    let reparented = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(reparented.first { $0.id == projectA.id.rawValue }?.parent == .area(area.id))
  }

  // MARK: Combined containment + blocks cycles at optimistic write (DO-87/DO-50)

  @Test("enqueue refuses a blocks edge that closes a combined containment+blocks cycle")
  func enqueueRejectsBlocksCycle() async throws {
    // Project P contains action A. A blocking P is a permanent deadlock: A lives
    // under the very project it blocks.
    let project = Project(title: "P")
    let action = Action(title: "A", status: .toDo, parent: .project(project.id))
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(.create(action))

    let deadlock = BlocksLink(from: .action(action.id), to: .project(project.id))
    #expect(throws: DatabaseClientError.rejected(.cycle)) {
      try databaseClient.enqueue(.create(deadlock))
    }
    // The refused link never materialized, and only the two valid writes remain
    // queued.
    let links = try await database.read { try BlocksLinkRecord.live.fetchAll($0) }
    #expect(links.isEmpty)
    #expect(try databaseClient.pendingMutations().count == 2)

    // A benign blocks edge to an unrelated *top-level* action is accepted.
    let other = Action(title: "B")
    try databaseClient.enqueue(.create(other))
    try databaseClient.enqueue(
      .create(BlocksLink(from: .project(project.id), to: .action(other.id)))
    )
    let after = try await database.read { try BlocksLinkRecord.live.fetchAll($0) }
    #expect(after.count == 1)
  }

  @Test("enqueue refuses a re-parent that closes a cycle only through an existing blocks edge")
  func enqueueRejectsReparentThroughBlocks() async throws {
    // Action X blocks project P; both top-level, no cycle yet.
    let project = Project(title: "P")
    let x = Action(title: "X")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(.create(x))
    try databaseClient.enqueue(.create(BlocksLink(from: .action(x.id), to: .project(project.id))))

    // Re-filing X under P closes the loop through the pre-existing blocks edge.
    #expect(throws: DatabaseClientError.rejected(.cycle)) {
      try databaseClient.enqueue(
        .setActionFields(x.id, [.status(.toDo), .parent(.project(project.id))])
      )
    }
    #expect(
      try await database.read { try ActionRecord.live.fetchAll($0) }.first {
        $0.id == x.id.rawValue
      }?.parent == nil
    )

    // Re-filing X under an unrelated new area is accepted.
    let area = Area(title: "Elsewhere")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(.setActionFields(x.id, [.status(.toDo), .parent(.area(area.id))]))
    #expect(
      try await database.read { try ActionRecord.live.fetchAll($0) }.first {
        $0.id == x.id.rawValue
      }?.parent == .area(area.id)
    )
  }

  // MARK: Client/server parity — identical world, identical verdict (DO-87/DO-50)

  /// One node of a parity scenario: a valid `setup` log, the `candidate`
  /// mutation whose verdict is under test, and the single verdict *both* layers
  /// must reach.
  private struct CycleScenario {
    let name: String
    let setup: [Mutation]
    let candidate: Mutation
    let expected: MutationRejectionReason?
  }

  /// Fold `setup` then apply `candidate` through **both** the server reconcile
  /// path (a fresh ``InMemoryMutationStore``) and the client optimistic path (a
  /// fresh in-memory SQLite fold), returning each layer's verdict. Both see the
  /// identical materialized world, so any disagreement is a real parity break —
  /// not the expected optimistic/rollback asymmetry (which arises only when the
  /// two layers see *different* state).
  private func bothLayerVerdicts(
    setup: [Mutation],
    candidate: Mutation
  ) async throws -> (client: MutationRejectionReason?, server: MutationRejectionReason?) {
    let store = InMemoryMutationStore()
    for mutation in setup { _ = try await store.append(mutation) }
    let server: MutationRejectionReason?
    do {
      _ = try await store.append(candidate)
      server = nil
    } catch MutationStoreError.rejected(let reason) { server = reason }

    let client: MutationRejectionReason? = try withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
      try $0.bootstrapDatabase()
    } operation: {
      @Dependency(\.databaseClient) var databaseClient
      for mutation in setup { try databaseClient.enqueue(mutation) }
      do {
        try databaseClient.enqueue(candidate)
        return nil
      } catch DatabaseClientError.rejected(let reason) { return reason }
    }

    return (client, server)
  }

  @Test("Client and server reach the identical combined-cycle verdict on every scenario")
  func clientServerCycleParity() async throws {
    var scenarios: [CycleScenario] = []

    // A self-block.
    let solo = Action(title: "solo")
    scenarios.append(
      CycleScenario(
        name: "self-block",
        setup: [.create(solo)],
        candidate: .create(BlocksLink(from: .action(solo.id), to: .action(solo.id))),
        expected: .cycle
      )
    )

    // A cycle through two blocks edges.
    let a2 = Action(title: "a")
    let b2 = Action(title: "b")
    scenarios.append(
      CycleScenario(
        name: "two-blocks",
        setup: [
          .create(a2), .create(b2), .create(BlocksLink(from: .action(a2.id), to: .action(b2.id))),
        ],
        candidate: .create(BlocksLink(from: .action(b2.id), to: .action(a2.id))),
        expected: .cycle
      )
    )

    // A cross-edge cycle: action A under project P now blocks P.
    let p3 = Project(title: "P")
    let a3 = Action(title: "A", status: .toDo, parent: .project(p3.id))
    scenarios.append(
      CycleScenario(
        name: "block-own-ancestor",
        setup: [.create(p3), .create(a3)],
        candidate: .create(BlocksLink(from: .action(a3.id), to: .project(p3.id))),
        expected: .cycle
      )
    )

    // A re-parent that closes a cycle only through an existing blocks edge.
    let p4 = Project(title: "P")
    let x4 = Action(title: "X")
    scenarios.append(
      CycleScenario(
        name: "reparent-through-blocks",
        setup: [
          .create(p4), .create(x4), .create(BlocksLink(from: .action(x4.id), to: .project(p4.id))),
        ],
        candidate: .setActionFields(x4.id, [.status(.toDo), .parent(.project(p4.id))]),
        expected: .cycle
      )
    )

    // A benign fan-out (shared blocker) — accepted by both.
    let a5 = Action(title: "a")
    let b5 = Action(title: "b")
    let c5 = Action(title: "c")
    scenarios.append(
      CycleScenario(
        name: "shared-blocker",
        setup: [
          .create(a5), .create(b5), .create(c5),
          .create(BlocksLink(from: .action(a5.id), to: .action(b5.id))),
        ],
        candidate: .create(BlocksLink(from: .action(a5.id), to: .action(c5.id))),
        expected: nil
      )
    )

    for scenario in scenarios {
      let (client, server) = try await bothLayerVerdicts(
        setup: scenario.setup,
        candidate: scenario.candidate
      )
      #expect(client == server, "layers disagree on \(scenario.name)")
      #expect(client == scenario.expected, "unexpected verdict on \(scenario.name)")
    }
  }

  // MARK: Convert hardening (§8.4, FU-03)

  @Test("enqueue refuses a convertToProject that re-materializes an inherited cycle")
  func enqueueRejectsConvertCycle() async throws {
    // A, addressed as either kind by the same raw UUID, and a separate project B.
    let sharedID = UUID()
    let aProject = EntityID<Project>(rawValue: sharedID)
    let aAction = EntityID<Action>(rawValue: sharedID)

    // Create A (top-level project); convert it to an action while it is still
    // childless; create B filed under A's project id; file A under B. Now
    // B -> A, and converting A back to a project would inherit -> B, closing
    // the loop A -> B -> A.
    try databaseClient.enqueue(.create(Project(id: aProject, title: "A")))
    try databaseClient.enqueue(.convertToAction(aProject))
    let bProject = Project(title: "B", parent: .project(aProject))
    try databaseClient.enqueue(.create(bProject))
    try databaseClient.enqueue(
      .setActionFields(aAction, [.status(.toDo), .parent(.project(bProject.id))])
    )

    #expect(throws: DatabaseClientError.rejected(.cycle)) {
      try databaseClient.enqueue(.convertToProject(aAction))
    }
    // The refused convert left A a live action, still filed under B.
    let actions = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(actions.first { $0.id == sharedID }?.parent == .project(bProject.id))
    let projects = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(projects.contains { $0.id == sharedID } == false)
  }

  @Test("enqueue refuses a convertToAction that would orphan live children")
  func enqueueRejectsConvertOrphan() async throws {
    let parent = Project(title: "P")
    try databaseClient.enqueue(.create(parent))
    let child = Project(title: "C", parent: .project(parent.id))
    try databaseClient.enqueue(.create(child))

    #expect(throws: DatabaseClientError.rejected(.wouldOrphanChildren)) {
      try databaseClient.enqueue(.convertToAction(parent.id))
    }
    // The project is untouched — still a live project, its child intact.
    let projects = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(projects.contains { $0.id == parent.id.rawValue })
    let actions = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(actions.contains { $0.id == parent.id.rawValue } == false)
  }

  @Test("enqueue accepts a convertToAction of a childless project and materializes the action")
  func enqueueAcceptsChildlessConvertToAction() async throws {
    let solo = Project(title: "Solo")
    try databaseClient.enqueue(.create(solo))
    try databaseClient.enqueue(.convertToAction(solo.id))

    let actions = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(actions.contains { $0.id == solo.id.rawValue })
    let projects = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(projects.contains { $0.id == solo.id.rawValue } == false)
  }

  // MARK: Convert fold parity with WorldState (§8.4, FU-07)

  // The client's convert folds (`convertActionToProject` /
  // `convertProjectToAction`, DatabaseClient.swift:~357) are hand-copied from the
  // reference `WorldState` fold, including their destination-tombstone-is-terminal
  // guards. These tests drive the materializer directly — through
  // `DatabaseClient.materialize`, bypassing enqueue's validation — so an
  // awkward-but-legal convert log can be built, then assert the live projection
  // equals `WorldState.materialize` of the identical list. `WorldState` is the
  // oracle both hand-copied folds must match, so a transcription slip in either
  // diverges from it and fails here.

  /// Fold `mutations` straight through the client materializer, then assert the
  /// resulting live Action/Project sets equal the `WorldState` oracle folded from
  /// the identical list. Sets (not arrays) so a projection-vs-oracle ordering
  /// difference is never mistaken for a fold divergence.
  private func expectClientFoldMatchesWorldState(_ mutations: [Mutation]) async throws {
    try await database.write { db in
      for mutation in mutations { try DatabaseClient.materialize(mutation, into: db) }
    }
    let world = WorldState.materialize(mutations)
    let actions = try await database.read { try ActionRecord.live.fetchAll($0) }.map(\.action)
    let projects = try await database.read { try ProjectRecord.live.fetchAll($0) }.map(\.project)
    #expect(Set(actions) == Set(world.liveActions))
    #expect(Set(projects) == Set(world.liveProjects))
  }

  @Test("convertToProject folds an action into a project, matching WorldState")
  func convertActionToProjectFoldMatchesWorldState() async throws {
    let action = Action(title: "Water the plants")
    try await expectClientFoldMatchesWorldState([.create(action), .convertToProject(action.id)])
  }

  @Test("convertToAction folds a project into an action, matching WorldState")
  func convertProjectToActionFoldMatchesWorldState() async throws {
    let project = Project(title: "Plant a garden")
    try await expectClientFoldMatchesWorldState([.create(project), .convertToAction(project.id)])
  }

  @Test("convertToProject into a tombstoned project id is terminal, matching WorldState")
  func convertActionIntoTombstonedProjectIsDropped() async throws {
    // A project once lived (and died) at the UUID a live action now occupies. The
    // destination-kind tombstone is terminal (DatabaseClient.swift:362), so the
    // convert is dropped and the entity stays a live action.
    let sharedID = UUID()
    let projectID = EntityID<Project>(rawValue: sharedID)
    let actionID = EntityID<Action>(rawValue: sharedID)
    try await expectClientFoldMatchesWorldState([
      .create(Project(id: projectID, title: "old life")), .deleteProject(projectID),
      .create(Action(id: actionID, title: "still an action")), .convertToProject(actionID),
    ])
  }

  @Test("convertToAction into a tombstoned action id is terminal, matching WorldState")
  func convertProjectIntoTombstonedActionIsDropped() async throws {
    // The symmetric guard (DatabaseClient.swift:375): an action once lived and
    // died at the UUID a live project now occupies, so converting the project
    // back into an action is dropped and it stays a live project.
    let sharedID = UUID()
    let actionID = EntityID<Action>(rawValue: sharedID)
    let projectID = EntityID<Project>(rawValue: sharedID)
    try await expectClientFoldMatchesWorldState([
      .create(Action(id: actionID, title: "old life")), .deleteAction(actionID),
      .create(Project(id: projectID, title: "still a project")), .convertToAction(projectID),
    ])
  }

  @Test("a convert round-trip action -> project -> action matches WorldState")
  func convertRoundTripFoldMatchesWorldState() async throws {
    let action = Action(title: "Round trip")
    try await expectClientFoldMatchesWorldState([
      .create(action), .convertToProject(action.id),
      .convertToAction(EntityID<Project>(rawValue: action.id.rawValue)),
    ])
  }

  // MARK: Tombstoned parent (§8.10, FU-02)

  @Test("enqueue refuses a non-Triage action filed under a tombstoned parent")
  func enqueueRejectsTombstonedParentCreate() async throws {
    // Materialize a project, then soft-delete (tombstone) it locally.
    let project = Project(title: "container")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(.deleteProject(project.id))

    // A new non-Triage action filed under the now-tombstoned project is
    // refused — "re-parenting under a deleted subtree" (PRD §8.10).
    let child = Action(title: "child", status: .toDo, parent: .project(project.id))
    #expect(throws: DatabaseClientError.rejected(.tombstonedReference)) {
      try databaseClient.enqueue(.create(child))
    }

    // A Triage capture under the same tombstoned parent is still accepted — its
    // parent is optional, so the stale reference is tolerated, never over-rejected.
    let triageChild = Action(title: "someday", status: .triage, parent: .project(project.id))
    try databaseClient.enqueue(.create(triageChild))

    // The refused To Do create left nothing behind: only the accepted writes
    // (project create+delete, the Triage capture) touched the store.
    let actions = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(actions.map(\.title) == ["someday"])
    #expect(try databaseClient.pendingMutations().count == 3)
  }

  @Test("enqueue refuses reparenting a live action onto a tombstoned parent")
  func enqueueRejectsTombstonedParentReparent() async throws {
    let project = Project(title: "container")
    let area = Area(title: "elsewhere")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(.create(area))
    // A live To Do action parented under the area.
    let action = Action(title: "task", status: .toDo, parent: .area(area.id))
    try databaseClient.enqueue(.create(action))

    // Delete the project, then try to reparent the action onto it.
    try databaseClient.enqueue(.deleteProject(project.id))
    #expect(throws: DatabaseClientError.rejected(.tombstonedReference)) {
      try databaseClient.enqueue(.setActionFields(action.id, [.parent(.project(project.id))]))
    }
    // The action keeps its original parent; the reparent never landed.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.first { $0.id == action.id.rawValue }?.parent == .area(area.id))
    #expect(try databaseClient.pendingMutations().count == 4)
  }

  // MARK: Reference integrity (DO-113/DO-18)

  @Test("enqueue refuses a createTagMembership naming a locally-tombstoned tag")
  func enqueueRejectsTagMembershipAgainstTombstonedTag() async throws {
    let action = Action(title: "task")
    let tag = Tag(name: "doomed")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.create(tag))
    try databaseClient.enqueue(.deleteTag(tag.id))

    let membership = TagMembership(actionID: action.id, tagID: tag.id)
    #expect(throws: DatabaseClientError.rejected(.tombstonedReference)) {
      try databaseClient.enqueue(.create(membership))
    }
    let live = try await database.read { try TagMembershipRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
  }

  @Test("enqueue refuses a createBlocksLink naming a locally-tombstoned endpoint")
  func enqueueRejectsBlocksLinkAgainstTombstonedEndpoint() async throws {
    let blocker = Project(title: "blocker")
    let blocked = Action(title: "blocked")
    try databaseClient.enqueue(.create(blocker))
    try databaseClient.enqueue(.create(blocked))
    try databaseClient.enqueue(.deleteProject(blocker.id))

    let link = BlocksLink(from: .project(blocker.id), to: .action(blocked.id))
    #expect(throws: DatabaseClientError.rejected(.tombstonedReference)) {
      try databaseClient.enqueue(.create(link))
    }
    let live = try await database.read { try BlocksLinkRecord.live.fetchAll($0) }
    #expect(live.isEmpty)
  }

  @Test("enqueue refuses writing an action's energy field to a locally-tombstoned option")
  func enqueueRejectsEnergyAgainstTombstonedOption() async throws {
    let action = Action(title: "task")
    let option = EnergyOption(name: "doomed", sortIndex: 0)
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.create(option))
    try databaseClient.enqueue(.deleteEnergyOption(option.id))

    #expect(throws: DatabaseClientError.rejected(.tombstonedReference)) {
      try databaseClient.enqueue(.setActionFields(action.id, [.energy(option.id)]))
    }
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.first?.energy == nil)
  }

  @Test(
    "enqueue tolerates a createTagMembership naming a tag not yet synced to this device — mirroring the parent-reference tolerance"
  ) func enqueueToleratesAbsentReference() async throws {
    let action = Action(title: "task")
    try databaseClient.enqueue(.create(action))
    let phantomTagID = EntityID<SharedModels.Tag>(rawValue: UUID())

    // Not rejected: `rejectAbsentReference` stays permissive client-side, the
    // same tolerance `enqueueToleratesAbsentParent()` exercises for a parent.
    try databaseClient.enqueue(.create(TagMembership(actionID: action.id, tagID: phantomTagID)))
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("enqueue tolerates a non-Triage action under a parent not yet synced to this device")
  func enqueueToleratesAbsentParent() async throws {
    // The server rejects an absent (`.unknown`) parent (FU-02), but the client
    // must NOT: the parent may have been created on another device and simply
    // not synced here yet, so its children can't be over-rejected up front. The
    // authoritative absent-parent check stays the server's call at reconcile.
    let phantom = Project(title: "created elsewhere")
    let child = Action(title: "child", status: .toDo, parent: .project(phantom.id))
    try databaseClient.enqueue(.create(child))

    let actions = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(actions.map(\.title) == ["child"])
    #expect(try databaseClient.pendingMutations().count == 1)
  }

  @Test(
    "enqueue surfaces a genuine parent-lookup read error instead of treating it as not-tombstoned"
  ) func enqueueSurfacesParentLookupError() async throws {
    // Force the parent-status lookup's SQLite read to fail by dropping the
    // projects table out from under it. A non-Triage action referencing a
    // project parent must then surface the underlying read error rather than
    // silently passing as if the parent were live (or reporting a validation
    // rejection) — the stash-and-rethrow path around the sync containment pass.
    try await database.write { db in try db.execute(sql: #"DROP TABLE "projects""#) }

    let orphan = Action(
      title: "child",
      status: .toDo,
      parent: .project(EntityID<Project>(rawValue: UUID()))
    )
    do {
      try databaseClient.enqueue(.create(orphan))
      Issue.record("expected enqueue to throw the parent-lookup read error")
    } catch let error as DatabaseClientError {
      Issue.record("expected the underlying read error, got a validation rejection: \(error)")
    } catch {
      // Expected: the genuine SQLite read error was surfaced, not swallowed.
    }
  }

  // MARK: Project materialization

  @Test("The UI can observe projects reactively") func observesProjectsReactively() async throws {
    @FetchAll(ProjectRecord.live) var records: [ProjectRecord]

    #expect(records.isEmpty)

    let project = Project(title: "Plant a garden")
    try databaseClient.enqueue(.create(project))
    try await $records.load()

    #expect(records.map(\.project) == [project])
  }

  @Test("setFields overwrites a materialized project field and still queues the mutation")
  func setFieldsUpdatesMaterializedProjectField() async throws {
    let area = Area(title: "Home")
    let project = Project(title: "Draft plan")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(
      .setProjectFields(
        project.id,
        [.projectTitle("Final plan"), .projectStatus(.active), .projectParent(.area(area.id))]
      )
    )

    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.count == 1)
    #expect(materialized.first?.title == "Final plan")
    #expect(materialized.first?.status == .active)
    #expect(materialized.first?.parent == .area(area.id))
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("setFields writes all three project dates through the SQLite fold")
  func setFieldsUpdatesMaterializedProjectDates() async throws {
    let project = Project(title: "Renovate kitchen")
    let due = Date(timeIntervalSince1970: 1_700_100_000)
    let deferredAt = Date(timeIntervalSince1970: 1_700_000_000)
    let planned = Date(timeIntervalSince1970: 1_700_050_000)
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(
      .setProjectFields(
        project.id,
        [.projectDueDate(due), .projectDeferDate(deferredAt), .projectPlannedDate(planned)]
      )
    )

    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first?.dueDate == due)
    #expect(materialized.first?.deferDate == deferredAt)
    #expect(materialized.first?.plannedDate == planned)
  }

  // MARK: Scalar urgencyCoefficient (DO-85)

  @Test("setFields writes and clears a project's urgencyCoefficient through the SQLite fold")
  func setFieldsUpdatesMaterializedProjectUrgencyCoefficient() async throws {
    let project = Project(title: "Renovate kitchen")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(.setProjectFields(project.id, [.projectUrgencyCoefficient(2.5)]))

    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first?.urgencyCoefficient == 2.5)

    try databaseClient.enqueue(.setProjectFields(project.id, [.projectUrgencyCoefficient(nil)]))
    let cleared = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(cleared.first?.urgencyCoefficient == nil)
  }

  // MARK: Review fields (DO-27)

  @Test("setFields writes and clears a project's review fields through the SQLite fold")
  func setFieldsUpdatesMaterializedProjectReviewFields() async throws {
    let due = Date(timeIntervalSince1970: 1_000)
    let project = Project(title: "Renovate kitchen")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(
      .setProjectFields(
        project.id,
        [
          .projectReviewChecklist(["Still worth it?", "Next action?"]),
          .projectReviewFrequency(.weekly), .projectReviewDate(due),
        ]
      )
    )

    let materialized = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(materialized.first?.reviewChecklist == ["Still worth it?", "Next action?"])
    #expect(materialized.first?.reviewFrequency == .weekly)
    #expect(materialized.first?.reviewDate == due)

    try databaseClient.enqueue(
      .setProjectFields(project.id, [.projectReviewFrequency(nil), .projectReviewDate(nil)])
    )
    let cleared = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(cleared.first?.reviewFrequency == nil)
    #expect(cleared.first?.reviewDate == nil)
    // The checklist is untouched by the clear — per-field LWW.
    #expect(cleared.first?.reviewChecklist == ["Still worth it?", "Next action?"])
  }

  @Test("delete tombstones the project so it drops out of the live projection")
  func deleteTombstonesProject() async throws {
    let project = Project(title: "Temporary project")
    try databaseClient.enqueue(.create(project))
    try databaseClient.enqueue(.deleteProject(project.id))

    let live = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(live.isEmpty)

    // The row is retained (tombstoned) so a re-create is ignored — a tombstone is
    // terminal, mirroring WorldState.
    try databaseClient.enqueue(.create(project))
    let stillGone = try await database.read { try ProjectRecord.live.fetchAll($0) }
    #expect(stillGone.isEmpty)
  }

  // MARK: Area materialization

  @Test("The UI can observe areas reactively") func observesAreasReactively() async throws {
    @FetchAll(AreaRecord.live) var records: [AreaRecord]

    #expect(records.isEmpty)

    let area = Area(title: "Health")
    try databaseClient.enqueue(.create(area))
    try await $records.load()

    #expect(records.map(\.area) == [area])
  }

  @Test("setFields overwrites a materialized area field and still queues the mutation")
  func setFieldsUpdatesMaterializedAreaField() async throws {
    let parent = Area(title: "Life")
    let area = Area(title: "Fitness")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(
      .setAreaFields(
        area.id,
        [.areaTitle("Wellness"), .areaStatus(.onHold), .areaParent(parent.id)]
      )
    )

    let materialized = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(materialized.count == 1)
    #expect(materialized.first?.title == "Wellness")
    #expect(materialized.first?.status == .onHold)
    #expect(materialized.first?.parent == parent.id.rawValue)
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("setFields writes and clears an area's urgencyCoefficient through the SQLite fold")
  func setFieldsUpdatesMaterializedAreaUrgencyCoefficient() async throws {
    let area = Area(title: "Fitness")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(.setAreaFields(area.id, [.areaUrgencyCoefficient(1.75)]))

    let materialized = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(materialized.first?.urgencyCoefficient == 1.75)

    try databaseClient.enqueue(.setAreaFields(area.id, [.areaUrgencyCoefficient(nil)]))
    let cleared = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(cleared.first?.urgencyCoefficient == nil)
  }

  @Test("setFields writes and clears an area's review fields through the SQLite fold")
  func setFieldsUpdatesMaterializedAreaReviewFields() async throws {
    let due = Date(timeIntervalSince1970: 2_000)
    let area = Area(title: "Health")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(
      .setAreaFields(
        area.id,
        [.areaReviewChecklist(["Balanced?"]), .areaReviewFrequency(.monthly), .areaReviewDate(due)]
      )
    )

    let materialized = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(materialized.first?.reviewChecklist == ["Balanced?"])
    #expect(materialized.first?.reviewFrequency == .monthly)
    #expect(materialized.first?.reviewDate == due)

    try databaseClient.enqueue(
      .setAreaFields(area.id, [.areaReviewFrequency(nil), .areaReviewDate(nil)])
    )
    let cleared = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(cleared.first?.reviewFrequency == nil)
    #expect(cleared.first?.reviewDate == nil)
    #expect(cleared.first?.reviewChecklist == ["Balanced?"])
  }

  @Test("delete tombstones the area so it drops out of the live projection")
  func deleteTombstonesArea() async throws {
    let area = Area(title: "Temporary area")
    try databaseClient.enqueue(.create(area))
    try databaseClient.enqueue(.deleteArea(area.id))

    let live = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(live.isEmpty)

    // The row is retained (tombstoned) so a re-create is ignored — a tombstone is
    // terminal, mirroring WorldState.
    try databaseClient.enqueue(.create(area))
    let stillGone = try await database.read { try AreaRecord.live.fetchAll($0) }
    #expect(stillGone.isEmpty)
  }

  // MARK: Persistence across re-open

  @Test("local optimistic project & area writes survive a re-open of the on-disk store")
  func localProjectAndAreaWritesSurviveReopen() async throws {
    // The suite's bootstrapped database is in-memory, so this test opens its own
    // on-disk store at an explicit, reopenable path — the same relaunch pattern
    // the vertical-slice integration test uses.
    let path = "\(NSTemporaryDirectory())whatdo-dbclient-reopen-\(UUID().uuidString).db"
    let project = Project(title: "Persisted project")
    let area = Area(title: "Persisted area")

    try await withDependencies {
      let database = try DatabasePool(path: path)
      try WhatDoDatabase.migrator().migrate(database)
      $0.defaultDatabase = database
    } operation: {
      @Dependency(\.databaseClient) var client
      try client.enqueue(.create(project))
      try client.enqueue(.create(area))
    }

    // "Relaunch": reopen the same file with a fresh connection and re-run the
    // (idempotent) migrator, exactly as the app entry point would.
    try await withDependencies {
      let database = try DatabasePool(path: path)
      try WhatDoDatabase.migrator().migrate(database)
      $0.defaultDatabase = database
    } operation: {
      @Dependency(\.defaultDatabase) var reopened
      @Dependency(\.databaseClient) var client
      let projects = try await reopened.read { try ProjectRecord.live.fetchAll($0) }
      let areas = try await reopened.read { try AreaRecord.live.fetchAll($0) }
      #expect(projects.map(\.project) == [project])
      #expect(areas.map(\.area) == [area])
      // The outbox survives too: the optimistic writes are still queued for push.
      #expect(try client.pendingMutations().count == 2)
    }
  }

  // MARK: DO-120 — App-Group erase-on-schema-change safety
  //
  // Regression coverage for the bug where GRDB's DEBUG-only
  // `eraseDatabaseOnSchemaChange` convenience wiped the shared, persistent
  // App-Group store — not a disposable per-test file — the instant a build
  // opened it without recognizing a migration the store had already applied.
  // That happens whenever another git worktree's DEBUG build (this repo runs
  // several in parallel) advances the shared store first: `grdb_migrations`
  // then names an identifier the next build's migrator has never registered,
  // GRDB's `hasSchemaChanges` reports true, and with the flag on it erases
  // before re-running migrations. These tests reproduce the wipe with the
  // flag on, then confirm real data survives with it off — both through the
  // migrator directly and through the `bootstrapDatabase(eraseDatabaseOnSchemaChangeInDebug:)`
  // seam that ``AppFeature/bootstrapLiveApp(baseURL:)`` actually calls for
  // the App-Group store.

  @Test(
    "erase-on-schema-change (on) wipes a store containing an unrecognized migration — reproduces DO-120"
  ) func eraseOnSchemaChangeWipesUnrecognizedMigrationStore() async throws {
    let path = "\(NSTemporaryDirectory())whatdo-dbclient-do120-erase-\(UUID().uuidString).db"
    let action = Action(title: "Real data that must survive")

    let database = try DatabasePool(path: path)
    try WhatDoDatabase.migrator().migrate(database)
    try await withDependencies {
      $0.defaultDatabase = database
    } operation: {
      @Dependency(\.databaseClient) var client
      try client.enqueue(.create(action))
    }

    // Simulate contamination by another worktree's DEBUG build having
    // already advanced the shared store past a migration this build's
    // migrator has never registered.
    try await database.write { db in
      try db.execute(
        sql: "INSERT INTO grdb_migrations (identifier) VALUES ('future-branch-migration')"
      )
    }

    // "Relaunch" with the historical DEBUG default (erase on): GRDB's
    // `hasSchemaChanges` sees the unrecognized applied migration and wipes
    // the store before re-running migrations — the bug this ticket fixes.
    let reopened = try DatabasePool(path: path)
    try WhatDoDatabase.migrator(eraseDatabaseOnSchemaChange: true).migrate(reopened)

    let survivors = try await reopened.read { try ActionRecord.live.fetchAll($0) }
    #expect(
      survivors.isEmpty,
      """
      expected erase-on-schema-change to reproduce the wipe here — if this now fails, GRDB's \
      hasSchemaChanges behavior has changed and the DO-120 regression tests need updating
      """
    )
  }

  @Test(
    "erase-on-schema-change (off) leaves a store with an unrecognized migration untouched — DO-120 fix"
  ) func eraseOffPreservesStoreWithUnrecognizedMigration() async throws {
    let path = "\(NSTemporaryDirectory())whatdo-dbclient-do120-preserve-\(UUID().uuidString).db"
    let action = Action(title: "June's real data")

    let database = try DatabasePool(path: path)
    try WhatDoDatabase.migrator().migrate(database)
    try await withDependencies {
      $0.defaultDatabase = database
    } operation: {
      @Dependency(\.databaseClient) var client
      try client.enqueue(.create(action))
    }

    try await database.write { db in
      try db.execute(
        sql: "INSERT INTO grdb_migrations (identifier) VALUES ('future-branch-migration')"
      )
    }

    // The flag ``AppFeature/bootstrapLiveApp(baseURL:)`` passes for the
    // App-Group store: the same contamination as above must not erase.
    let reopened = try DatabasePool(path: path)
    try WhatDoDatabase.migrator(eraseDatabaseOnSchemaChange: false).migrate(reopened)

    let survivors = try await reopened.read { try ActionRecord.live.fetchAll($0) }
    #expect(survivors.map(\.action) == [action])
  }

  @Test(
    "bootstrapDatabase(eraseDatabaseOnSchemaChangeInDebug: false) protects an existing store through the DependencyValues seam"
  ) func bootstrapDatabaseThreadsErasureFlagToProtectExistingStore() async throws {
    let path = "\(NSTemporaryDirectory())whatdo-dbclient-do120-bootstrap-\(UUID().uuidString).db"
    let action = Action(title: "Bootstrapped, then contaminated")

    // `SQLiteData.defaultDatabase(path:)` only honors an explicit `path`
    // under the `.live` context — under `.test` (this suite's ambient
    // context) it ignores `path` entirely and opens an isolated temp file,
    // by design, so every test gets its own store. Forcing `.live` here is
    // what makes `path` behave the way it does for the real
    // `bootstrapLiveApp` call this test stands in for. It has to be set in
    // an outer `withDependencies` and read back from the ambient context by
    // the nested calls below — a `@Dependency` read inside the very closure
    // that mutates `$0` still sees the *old* ambient value, since the
    // mutation only takes effect for that `withDependencies` call's own
    // `operation`.
    try await withDependencies {
      $0.context = .live
    } operation: {
      try await withDependencies {
        try $0.bootstrapDatabase(path: path)
      } operation: {
        @Dependency(\.databaseClient) var client
        try client.enqueue(.create(action))
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
          try db.execute(
            sql: "INSERT INTO grdb_migrations (identifier) VALUES ('future-branch-migration')"
          )
        }
      }

      // Exactly the call `bootstrapLiveApp` makes, minus the App-Group path
      // resolution — this is the seam under test, not the container lookup.
      try await withDependencies {
        try $0.bootstrapDatabase(path: path, eraseDatabaseOnSchemaChangeInDebug: false)
      } operation: {
        @Dependency(\.defaultDatabase) var reopened
        let survivors = try await reopened.read { try ActionRecord.live.fetchAll($0) }
        #expect(survivors.map(\.action) == [action])
      }
    }
  }

  // MARK: Cursor & server acknowledgement

  @Test("the pull cursor defaults to initial and round-trips") func pullCursorRoundTrips() throws {
    #expect(try databaseClient.pullCursor() == .initial)

    try databaseClient.setPullCursor(PullCursor(lastSequence: 42))
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 42))
  }

  @Test("applying server mutations advances the cursor and clears the acked outbox entry")
  func applyServerMutationsAdvancesCursorAndClearsOutbox() async throws {
    let action = Action(title: "Sync me")
    let local = Mutation.create(action)
    try databaseClient.enqueue(local)
    #expect(try databaseClient.pendingMutations().count == 1)

    var ordered = local
    ordered.sequence = 7
    try databaseClient.applyServerMutations([ordered])

    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 7))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])
  }

  @Test("acknowledge removes the named mutations from the outbox")
  func acknowledgeRemovesFromOutbox() throws {
    let first = Mutation.create(Action(title: "One"))
    let second = Mutation.create(Action(title: "Two"))
    try databaseClient.enqueue(first)
    try databaseClient.enqueue(second)
    #expect(try databaseClient.pendingMutations().count == 2)

    try databaseClient.acknowledge([first.id])
    let pending = try databaseClient.pendingMutations()
    #expect(pending.map(\.id) == [second.id])
  }

  // MARK: Pull re-folds the pending outbox (DO-123 resurrection race)

  // `WorldState.totallyOrdered` puts every still-unsequenced (pending) local
  // write *after* any sequenced write, so a pending mutation must remain the
  // last writer for every field it touched — even after a racing pull applies a
  // sequenced peer write to the same row. `applyServerMutations` therefore
  // re-materializes the pending outbox on top of each folded batch. These two
  // tests span the class of clobbers: the CoefficientRecord row-presence delete
  // (the only kind where a pulled SET can *resurrect* a row a pending Reset
  // removed), and an ordinary SET-vs-SET on a keyed row.

  @Test(
    "DO-123: a pulled sequenced SET can't resurrect a CoefficientRecord row a pending Reset deleted"
  ) func pulledSetDoesNotResurrectResetCoefficient() async throws {
    // Priority .high is customized locally from an already-synced SET (cleared
    // from the outbox, as if pushed and accepted).
    try databaseClient.enqueue(.setCoefficient(.high, to: 2.5))
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))

    // The user taps Reset on .high: an unsequenced delete-on-nil, still pending.
    let reset = Mutation.setCoefficientConfigFields([.coefficient(.high, nil)])
    try databaseClient.enqueue(reset)
    let afterReset = try await database.read { try CoefficientRecord.all.fetchAll($0) }
    #expect(afterReset.isEmpty)  // sanity: the Reset removed the row

    // A racing pull delivers a peer's older, now-sequenced SET for the same field.
    var peerSet = Mutation.setCoefficient(.high, to: 0.5)
    peerSet.sequence = 5
    #expect(peerSet.id != reset.id)  // distinct ids: the id-match ack can't drop our Reset
    try databaseClient.applyServerMutations([peerSet])

    // The unsequenced Reset sorts last, so the row must stay absent — not be
    // resurrected to the peer's stale 0.5.
    let coefficients = try await database.read { try CoefficientRecord.all.fetchAll($0) }
    #expect(coefficients.isEmpty)
    // And the Reset survives in the outbox to push on a later pass.
    #expect(try databaseClient.pendingMutations().map(\.id) == [reset.id])
  }

  @Test("a pulled sequenced field SET can't clobber a pending local edit to the same field")
  func pulledSetDoesNotClobberPendingActionEdit() async throws {
    // An action exists locally from an already-synced create (sequenced, no
    // outbox entry).
    let action = Action(title: "Original")
    var seededCreate = Mutation.create(action)
    seededCreate.sequence = 1
    try databaseClient.applyServerMutations([seededCreate])
    #expect(try databaseClient.pendingMutations().isEmpty)

    // A local edit to the title, still unsequenced and pending.
    let localEdit = Mutation.setActionFields(action.id, [.title("Local edit")])
    try databaseClient.enqueue(localEdit)
    let afterEdit = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(afterEdit.first?.title == "Local edit")

    // A racing pull delivers a peer's sequenced edit to the same field.
    var peerEdit = Mutation.setActionFields(action.id, [.title("Peer edit")])
    peerEdit.sequence = 2
    try databaseClient.applyServerMutations([peerEdit])

    // The unsequenced local edit sorts last, so it must still win.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.first?.title == "Local edit")
    #expect(try databaseClient.pendingMutations().map(\.id) == [localEdit.id])
  }
}
