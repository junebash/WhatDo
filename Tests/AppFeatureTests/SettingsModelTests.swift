import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing
import UrgencyEngine

@testable import AppFeature
@testable import DatabaseClient

/// ``SettingsModel`` tests (DO-21): the priority/term-knob "default vs
/// override" projection, both write paths (per-priority ``Mutation/setCoefficient``,
/// term-knob ``Mutation/setCoefficientConfigFields``), `resetKnobToDefault`'s
/// documented "writes the literal default back" semantics, and the energy-
/// option create/rename/reorder/delete surface. Mirrors
/// ``TagManagementModelTests``'s traits and read-back idiom: seed
/// prerequisite rows by writing straight to the store, then read the model's
/// own reactive projection or `pendingMutations()` to prove the write's
/// effect.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct SettingsModelTests {
  // MARK: priorityKnobs

  @Test("priorityKnobs reports the engine default, unoverridden, when no row exists")
  func priorityKnobsDefaultsWhenUnset() async throws {
    let model = SettingsModel()
    try await model.load()

    let row = try #require(model.priorityKnobs.first { $0.kind == .priority(.high) })
    #expect(row.value == PriorityTerm.defaultCoefficients[.high])
    #expect(row.isOverridden == false)
  }

  @Test("priorityKnobs reflects a seeded override and marks it Custom")
  func priorityKnobsReflectsOverride() async throws {
    try seedCoefficient(priority: .medium, value: 9)
    let model = SettingsModel()
    try await model.load()

    let row = try #require(model.priorityKnobs.first { $0.kind == .priority(.medium) })
    #expect(row.value == 9)
    #expect(row.isOverridden == true)
  }

  @Test(
    "DO-123: an explicit override numerically equal to the engine default still reads Custom, not Default"
  ) func priorityKnobsExplicitOverrideEqualToDefaultIsStillCustom() async throws {
    // The exact conflation DO-123 exists to fix: "Custom" must mean "the user
    // explicitly set this field" (row/column presence), never "the resolved
    // value happens to differ from the engine default." A naive
    // value-equality check for `isOverridden` would wrongly read this back as
    // Default.
    let defaultValue = try #require(PriorityTerm.defaultCoefficients[.medium])
    try seedCoefficient(priority: .medium, value: defaultValue)
    let model = SettingsModel()
    try await model.load()

    let row = try #require(model.priorityKnobs.first { $0.kind == .priority(.medium) })
    #expect(row.value == defaultValue)
    #expect(row.isOverridden == true)
  }

  @Test("priorityKnobs lists all four levels in Priority's declared order")
  func priorityKnobsListsAllFourInOrder() async throws {
    let model = SettingsModel()
    try await model.load()

    #expect(
      model.priorityKnobs.map(\.kind) == [
        .priority(.none), .priority(.low), .priority(.medium), .priority(.high),
      ]
    )
  }

  // MARK: termKnobs

  @Test("termKnobs reports every engine default, unoverridden, with no config row")
  func termKnobsDefaultWhenUnset() async throws {
    let model = SettingsModel()
    try await model.load()

    let due = try #require(model.termKnobs.first { $0.kind == .due })
    #expect(due.value == DueDateTerm.defaultCoefficient)
    #expect(due.isOverridden == false)

    let plannedCap = try #require(model.termKnobs.first { $0.kind == .plannedCap })
    #expect(plannedCap.value == PlannedDateTerm.defaultCap)
    #expect(plannedCap.isOverridden == false)
  }

  @Test("termKnobs reflects a seeded config-row override") func termKnobsReflectsOverride()
    async throws
  {
    try seedCoefficientConfig(triageModifierCoefficient: 20)
    let model = SettingsModel()
    try await model.load()

    let row = try #require(model.termKnobs.first { $0.kind == .triageModifier })
    #expect(row.value == 20)
    #expect(row.isOverridden == true)
  }

  @Test(
    "DO-123: a term-knob override numerically equal to the engine default still reads Custom, not Default"
  ) func termKnobsExplicitOverrideEqualToDefaultIsStillCustom() async throws {
    // The singleton-column analogue of
    // `priorityKnobsExplicitOverrideEqualToDefaultIsStillCustom` above — the
    // column is non-`nil` (explicitly written), so `isOverridden` must read
    // `true` even though the number matches `DueDateTerm.defaultCoefficient`.
    try seedCoefficientConfig(dueCoefficient: DueDateTerm.defaultCoefficient)
    let model = SettingsModel()
    try await model.load()

    let row = try #require(model.termKnobs.first { $0.kind == .due })
    #expect(row.value == DueDateTerm.defaultCoefficient)
    #expect(row.isOverridden == true)
  }

  // MARK: setKnob

  @Test("setKnob(.priority) mints exactly one setCoefficient mutation") func setKnobPriorityWrites()
    async throws
  {
    @Dependency(\.databaseClient) var databaseClient
    let model = SettingsModel()

    #expect(model.setKnob(.priority(.low), to: 4) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.coefficient(.low, 4)])
    #expect(mutations[0].entityKind == .coefficientConfig)
  }

  @Test("setKnob(.due) mints a setCoefficientConfigFields mutation targeting dueCoefficient")
  func setKnobDueWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = SettingsModel()

    #expect(model.setKnob(.due, to: 2.5) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.dueCoefficient(2.5)])
  }

  @Test(
    "DO-123: resetKnobToDefault clears a term knob back to unset (nil), not a resolved literal value"
  ) func resetKnobToDefaultClearsToUnset() async throws {
    try seedCoefficientConfig(blockingMagnitudeCoefficient: 99)
    let model = SettingsModel()
    try await model.load()

    #expect(model.resetKnobToDefault(.blockingMagnitude) == true)

    @Dependency(\.databaseClient) var databaseClient
    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.blockingMagnitudeCoefficient(nil)])

    try await model.load()

    let row = try #require(model.termKnobs.first { $0.kind == .blockingMagnitude })
    // Reads back the engine default (nothing overrides it any more)…
    #expect(row.value == BlockingTerm.defaultCoefficient)
    // …but is truthfully reported as Default, not Custom: the write actually
    // restored the unset state rather than merely pinning today's default
    // number.
    #expect(row.isOverridden == false)
  }

  @Test("DO-123: resetKnobToDefault on a priority knob clears back to unset (nil)")
  func resetKnobToDefaultClearsPriorityToUnset() async throws {
    try seedCoefficient(priority: .medium, value: 9)
    let model = SettingsModel()
    try await model.load()

    #expect(model.resetKnobToDefault(.priority(.medium)) == true)

    @Dependency(\.databaseClient) var databaseClient
    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.coefficient(.medium, nil)])
    #expect(mutations[0].entityKind == .coefficientConfig)

    try await model.load()

    let row = try #require(model.priorityKnobs.first { $0.kind == .priority(.medium) })
    #expect(row.value == PriorityTerm.defaultCoefficients[.medium])
    #expect(row.isOverridden == false)
  }

  @Test("resetKnobToDefault on an already-unset knob is a no-op write that still succeeds")
  func resetKnobToDefaultOnUnsetKnobIsHarmless() async throws {
    let model = SettingsModel()
    try await model.load()

    #expect(model.resetKnobToDefault(.due) == true)

    @Dependency(\.databaseClient) var databaseClient
    #expect(try databaseClient.pendingMutations().count == 1)

    try await model.load()
    let row = try #require(model.termKnobs.first { $0.kind == .due })
    #expect(row.isOverridden == false)
  }

  @Test("a knob write failure surfaces errorMessage, returns false")
  func setKnobWriteFailureSurfacesError() throws {
    struct SomeError: Error {}

    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = SettingsModel()

      #expect(model.setKnob(.due, to: 1) == false)
      #expect(model.errorMessage != nil)
    }
  }

  // MARK: energyOptions — create / rename / delete

  @Test("createEnergyOption mints exactly one createEnergyOption mutation and the row materializes")
  func createEnergyOptionWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = SettingsModel()

    #expect(model.createEnergyOption(named: "Deep focus") == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .createEnergyOption(let option) = mutations[0].operation else {
      Issue.record("expected a createEnergyOption mutation")
      return
    }
    #expect(option.name == "Deep focus")
    try await model.load()
    #expect(model.energyOptions.contains { $0.name == "Deep focus" })
  }

  @Test("createEnergyOption is a no-op for a blank/whitespace-only name")
  func createEnergyOptionBlankIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = SettingsModel()

    #expect(model.createEnergyOption(named: "   ") == false)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("createEnergyOption assigns the next sortIndex after the current max")
  func createEnergyOptionAssignsNextSortIndex() async throws {
    _ = try seedEnergyOption(name: "High", sortIndex: 0)
    _ = try seedEnergyOption(name: "Low", sortIndex: 5)
    let model = SettingsModel()
    try await model.load()

    #expect(model.createEnergyOption(named: "Medium") == true)

    @Dependency(\.databaseClient) var databaseClient
    let mutations = try databaseClient.pendingMutations()
    guard case .createEnergyOption(let option) = mutations[0].operation else {
      Issue.record("expected a createEnergyOption mutation")
      return
    }
    #expect(option.sortIndex == 6)
  }

  @Test("rename writes an energyOptionName field change") func renameEnergyOptionWrites()
    async throws
  {
    let option = try seedEnergyOption(name: "High", sortIndex: 0)
    let model = SettingsModel()

    #expect(model.rename(option.id, to: "Very High") == true)

    @Dependency(\.databaseClient) var databaseClient
    let mutations = try databaseClient.pendingMutations()
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.energyOptionName("Very High")])
  }

  @Test("delete clears every referencing action's energy field before tombstoning the option")
  func deleteEnergyOptionCascadesClearThenTombstone() async throws {
    let option = try seedEnergyOption(name: "High", sortIndex: 0)
    let user = try seedAction(title: "Ship it", energy: option.id)
    let model = SettingsModel()
    try await model.load()

    #expect(model.delete(option.id) == true)

    @Dependency(\.databaseClient) var databaseClient
    let mutations = try databaseClient.pendingMutations()
    // The DO-113 ReferenceCascade batch: the referencing action's energy clear
    // first, then the option's own tombstone — the clear must precede the
    // delete so no action is ever left pointing at a dead option id.
    #expect(mutations.count == 2)
    #expect(mutations[0].entityID == user.id.rawValue)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields energy-clear as the first mutation")
      return
    }
    #expect(changes == [.energy(nil)])
    guard case .delete = mutations[1].operation else {
      Issue.record("expected the option's own delete as the last mutation")
      return
    }
    #expect(mutations[1].entityID == option.id.rawValue)
    #expect(mutations[1].entityKind == .energyOption)
  }

  @Test("delete of an unreferenced option mints only its own tombstone")
  func deleteUnreferencedEnergyOptionTombstonesOnly() async throws {
    let option = try seedEnergyOption(name: "High", sortIndex: 0)
    let model = SettingsModel()
    try await model.load()

    #expect(model.delete(option.id) == true)

    @Dependency(\.databaseClient) var databaseClient
    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .delete = mutations[0].operation else {
      Issue.record("expected a delete mutation")
      return
    }
    #expect(mutations[0].entityKind == .energyOption)
  }

  // MARK: energyOptions — reorder

  @Test("moveDown swaps sortIndex with the immediate successor") func moveDownSwapsWithSuccessor()
    async throws
  {
    let first = try seedEnergyOption(name: "High", sortIndex: 0)
    _ = try seedEnergyOption(name: "Medium", sortIndex: 1)
    let model = SettingsModel()
    try await model.load()

    #expect(model.moveDown(first.id) == true)
    try await model.load()

    let byName = Dictionary(uniqueKeysWithValues: model.energyOptionRecords.map { ($0.name, $0) })
    #expect(byName["High"]?.sortIndex == 1)
    #expect(byName["Medium"]?.sortIndex == 0)
  }

  @Test("moveUp on the first row is a no-op that writes nothing") func moveUpOnFirstRowIsNoOp()
    async throws
  {
    let first = try seedEnergyOption(name: "High", sortIndex: 0)
    _ = try seedEnergyOption(name: "Medium", sortIndex: 1)
    let model = SettingsModel()
    try await model.load()

    #expect(model.moveUp(first.id) == false)

    @Dependency(\.databaseClient) var databaseClient
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("moveDown on the last row is a no-op that writes nothing") func moveDownOnLastRowIsNoOp()
    async throws
  {
    _ = try seedEnergyOption(name: "High", sortIndex: 0)
    let last = try seedEnergyOption(name: "Medium", sortIndex: 1)
    let model = SettingsModel()
    try await model.load()

    #expect(model.moveDown(last.id) == false)

    @Dependency(\.databaseClient) var databaseClient
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("moveEnergyOptions applies a drag permutation, rewriting only the rows that moved")
  func moveEnergyOptionsAppliesDragPermutation() async throws {
    _ = try seedEnergyOption(name: "High", sortIndex: 0)
    _ = try seedEnergyOption(name: "Medium", sortIndex: 1)
    _ = try seedEnergyOption(name: "Low", sortIndex: 2)
    let model = SettingsModel()
    try await model.load()

    // Drag the first row below the last (onMove semantics: destination is the
    // insertion offset in the pre-removal array, so "to the end" is count).
    #expect(model.moveEnergyOptions(fromOffsets: [0], toOffset: 3) == true)
    try await model.load()

    let byName = Dictionary(uniqueKeysWithValues: model.energyOptionRecords.map { ($0.name, $0) })
    #expect(byName["Medium"]?.sortIndex == 0)
    #expect(byName["Low"]?.sortIndex == 1)
    #expect(byName["High"]?.sortIndex == 2)

    // All three rows shifted, so all three were rewritten — but no more than
    // that: one setFields mutation per moved row, none for a same-place drag.
    @Dependency(\.databaseClient) var databaseClient
    #expect(try databaseClient.pendingMutations().count == 3)
  }

  @Test("moveEnergyOptions with a same-place drag writes nothing")
  func moveEnergyOptionsSamePlaceDragIsNoOp() async throws {
    _ = try seedEnergyOption(name: "High", sortIndex: 0)
    _ = try seedEnergyOption(name: "Medium", sortIndex: 1)
    let model = SettingsModel()
    try await model.load()

    // Dropping row 0 back at offset 0 (or its own pre-removal slot, offset 1)
    // is the drag that went nowhere.
    #expect(model.moveEnergyOptions(fromOffsets: [0], toOffset: 0) == false)
    #expect(model.moveEnergyOptions(fromOffsets: [0], toOffset: 1) == false)

    @Dependency(\.databaseClient) var databaseClient
    #expect(try databaseClient.pendingMutations().isEmpty)
  }
}

// MARK: - Seed helpers (direct DB writes, bypassing SyncEngine so
// pendingMutations() reflects only what SettingsModel itself produces)

@MainActor private func seedCoefficient(priority: Priority, value: Double) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try CoefficientRecord.upsert { CoefficientRecord(priority: priority, value: value) }.execute(db)
  }
}

@MainActor private func seedCoefficientConfig(
  dueCoefficient: Double? = nil,
  plannedCoefficient: Double? = nil,
  plannedBaseBoost: Double? = nil,
  plannedGrowthPerDay: Double? = nil,
  plannedCap: Double? = nil,
  triageModifierCoefficient: Double? = nil,
  blockingMagnitudeCoefficient: Double? = nil
) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try CoefficientConfigRecord.upsert {
      CoefficientConfigRecord(
        dueCoefficient: dueCoefficient,
        plannedCoefficient: plannedCoefficient,
        plannedBaseBoost: plannedBaseBoost,
        plannedGrowthPerDay: plannedGrowthPerDay,
        plannedCap: plannedCap,
        triageModifierCoefficient: triageModifierCoefficient,
        blockingMagnitudeCoefficient: blockingMagnitudeCoefficient
      )
    }.execute(db)
  }
}

@MainActor private func seedEnergyOption(
  name: String,
  sortIndex: Int,
  tombstoned: Bool = false
) throws -> EnergyOption {
  @Dependency(\.defaultDatabase) var database
  let option = EnergyOption(name: name, sortIndex: sortIndex)
  try database.write { db in
    try EnergyOptionRecord.upsert { EnergyOptionRecord(option, tombstoned: tombstoned) }.execute(db)
  }
  return option
}

@MainActor private func seedAction(
  title: String,
  energy: SharedUtilities.EntityID<EnergyOption>? = nil
) throws -> Action {
  @Dependency(\.defaultDatabase) var database
  let action = Action(title: title, status: .triage, energy: energy)
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
  return action
}
