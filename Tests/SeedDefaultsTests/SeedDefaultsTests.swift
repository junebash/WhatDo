import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Testing
import ViewSpec

@testable import DatabaseClient
@testable import SeedDefaults

/// DO-114 (seed on first run) and DO-110 (reset a seeded entity to its
/// shipped default) — both live in the `SeedDefaults` module (see its doc
/// comment for why they're paired). Every test drives the exact same
/// ``DatabaseClient/enqueue`` path a real optimistic write uses, so a passing
/// suite here is evidence the seeded rows are indistinguishable from
/// user-created ones — not a parallel code path with its own bugs.
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct SeedDefaultsTests {
  @Dependency(\.databaseClient) var databaseClient
  @Dependency(\.defaultDatabase) var database

  // MARK: - DO-114: seed on first run

  @Test("an empty store seeds Today plus the three default energy options, queued for push")
  func seedsIntoEmptyStore() throws {
    try SeedDefaults.seedIfNeeded()

    let presets = try database.read { db in try PresetRecord.live.fetchAll(db) }
    #expect(presets.map(\.preset) == [.today])

    let options = try database.read { db in try EnergyOptionRecord.live.fetchAll(db) }
    #expect(options.map(\.energyOption) == EnergyOption.shippedDefaults)

    // Every seeded row rode the normal outbox, exactly like a user create.
    let pending = try databaseClient.pendingMutations()
    #expect(pending.count == 4)
    #expect(
      pending.allSatisfy {
        if case .createPreset = $0.operation {
          return true
        } else {
          return $0.entityKind == .energyOption
        }
      }
    )
  }

  @Test("a second call on an already-seeded store is a no-op: no new mutations are queued")
  func idempotentAcrossRelaunches() throws {
    try SeedDefaults.seedIfNeeded()
    let firstPassCount = try databaseClient.pendingMutations().count

    try SeedDefaults.seedIfNeeded()
    let secondPassCount = try databaseClient.pendingMutations().count

    #expect(firstPassCount == 4)
    #expect(secondPassCount == firstPassCount)
  }

  @Test("a seeded row the user deleted stays deleted: seeding never resurrects a tombstone")
  func doesNotResurrectATombstonedSeed() throws {
    try SeedDefaults.seedIfNeeded()
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))
    try databaseClient.enqueue(.deletePreset(Preset.todayID))
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))

    try SeedDefaults.seedIfNeeded()

    let presets = try database.read { db in
      try PresetRecord.where { $0.id.eq(Preset.todayID.rawValue) }.fetchAll(db)
    }
    #expect(presets.count == 1)
    #expect(presets.first?.tombstoned == true)
    // No stray re-create landed in the outbox for the tombstoned id — the
    // prior create and delete were already acknowledged above, so the outbox
    // should be empty again.
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("a live, user-edited seeded row is left alone: seeding never overwrites it")
  func doesNotClobberAnExistingLiveRow() throws {
    try SeedDefaults.seedIfNeeded()
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))
    try databaseClient.enqueue(.setPresetFields(Preset.todayID, [.presetName("My Today")]))

    try SeedDefaults.seedIfNeeded()

    let preset = try database.read { db in
      try PresetRecord.find(Preset.todayID.rawValue).fetchOne(db)
    }
    #expect(preset?.name == "My Today")
    // The rename is still the only pending write — no re-seed mutation joined it.
    let pending = try databaseClient.pendingMutations()
    #expect(pending.count == 1)
  }

  // MARK: - DO-110: reset a seeded entity to its shipped default

  @Test("resetting a renamed preset restores its shipped fields via setFields, not create/delete")
  func resetRestoresShippedPresetFields() throws {
    try SeedDefaults.seedIfNeeded()
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))
    try databaseClient.enqueue(
      .setPresetFields(Preset.todayID, [.presetName("My Today"), .presetSortIndex(5)])
    )
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))

    try SeedDefaults.resetPresetToDefault(Preset.todayID)

    let pending = try databaseClient.pendingMutations()
    #expect(pending.count == 1)
    guard case .setFields(let changes) = pending.first?.operation else {
      Issue.record(
        "expected a setFields reset, got \(String(describing: pending.first?.operation))"
      )
      return
    }
    #expect(Set(changes) == Set([.presetName("Today"), .presetSortIndex(0)]))

    let preset = try database.read { db in
      try PresetRecord.find(Preset.todayID.rawValue).fetchOne(db)
    }
    #expect(preset?.preset == .today)
  }

  @Test("resetting a preset already at its shipped default writes no mutation at all")
  func resetIsANoOpWhenAlreadyDefault() throws {
    try SeedDefaults.seedIfNeeded()
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))

    try SeedDefaults.resetPresetToDefault(Preset.todayID)

    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("resetting a renamed energy option restores High's shipped name")
  func resetRestoresShippedEnergyOptionFields() throws {
    try SeedDefaults.seedIfNeeded()
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))
    try databaseClient.enqueue(
      .setEnergyOptionFields(EnergyOption.highID, [.energyOptionName("Intense")])
    )
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))

    try SeedDefaults.resetEnergyOptionToDefault(EnergyOption.highID)

    let option = try database.read { db in
      try EnergyOptionRecord.find(EnergyOption.highID.rawValue).fetchOne(db)
    }
    #expect(option?.name == "High")
  }

  @Test("resetting a tombstoned seeded row is a no-op: reset never resurrects")
  func resetDoesNotResurrectATombstonedRow() throws {
    try SeedDefaults.seedIfNeeded()
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))
    try databaseClient.enqueue(.deletePreset(Preset.todayID))
    try databaseClient.acknowledge(try databaseClient.pendingMutations().map(\.id))

    try SeedDefaults.resetPresetToDefault(Preset.todayID)

    #expect(try databaseClient.pendingMutations().isEmpty)
    let preset = try database.read { db in
      try PresetRecord.find(Preset.todayID.rawValue).fetchOne(db)
    }
    #expect(preset?.tombstoned == true)
  }

  @Test("resetting an id that isn't a shipped default is a no-op") func resetIgnoresAnUnknownID()
    throws
  {
    let unknownID = EntityID<Preset>.generate()
    try SeedDefaults.resetPresetToDefault(unknownID)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }
}
