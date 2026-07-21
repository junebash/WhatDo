// SeedDefaults
//
// DO-114/DO-110: the shipped-default lifecycle for synced "seeded entity"
// config — today the Today preset (DO-35/DO-99) and the default High/Medium/
// Low energy options (DO-52), and whatever future seeded config joins them.
// Two responsibilities live here, deliberately paired in one small module
// rather than split across two: seed-on-first-run (create a shipped default
// if this store has never seen its well-known id) and reset-to-default
// (restore an existing seeded row's fields back to shipped values via
// `setFields`, never delete+recreate). Both are the same "read local state,
// decide, write through the normal optimistic path" shape, just applied at
// opposite ends of a row's life — see each function's doc for why.
//
// This module is deliberately concrete — two named entry points per
// direction, one per entity kind — not a generic `SeededEntity` protocol
// spanning both. `SharedMutations/Mutation.Operation`'s own doc comment
// explains why creates are "one typed case per entity kind, not a single
// generic": it keeps every payload fully typed end-to-end with no `Any`/
// force-cast. The same reasoning holds here for only two conformers today —
// a third seeded kind arriving later copies-and-adapts a function pair,
// exactly like adding a new `Mutation` case already does (see that type's
// "mechanical recipe" doc).

import DatabaseClient
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import ViewSpec

public enum SeedDefaults {

  // MARK: - DO-114: seed on first run

  /// Seed every shipped default entity this store hasn't seen yet: the Today
  /// preset (``ViewSpec/Preset/today``) and the default energy-option set
  /// (``SharedModels/EnergyOption/shippedDefaults``). Synchronous and
  /// network-free — it only touches local storage via ``DatabaseClient``'s
  /// normal optimistic-write path (``DatabaseClient/enqueue``), so a seeded
  /// row is indistinguishable from a user-created one: it materializes
  /// immediately and rides the next push like any other outbox entry.
  ///
  /// **Idempotency is the whole point.** Each well-known id is checked
  /// against local storage *in any state — live or tombstoned* — before
  /// writing: a relaunch finds the row already live and skips it; a user who
  /// deleted a seeded row finds it tombstoned and it is never resurrected.
  /// That alone makes repeat calls on one device safe — call this on every
  /// launch without guarding it with a separate "have I ever seeded"
  /// UserDefaults flag, which couldn't express either case above.
  ///
  /// **What this does NOT fully solve: two devices seeding independently
  /// before their first sync.** Both start from an empty store, both pass the
  /// local "absent" check, and both mint a `create` at the same well-known
  /// id. The server (and every fold — see the `applyCreate` methods in
  /// ``SharedMutations/WorldState``, `DatabaseClient`, and
  /// `PostgresMutationStore`) upserts a *live* duplicate-id create
  /// unconditionally rather than rejecting it, so whichever create lands
  /// later in the total order — even if it's the older, no-op-content one —
  /// silently overwrites whatever the other device (or a user edit made in
  /// between) had written. Calling this only *after* the launch sync pull
  /// (see ``AppFeature/AppModel/seedDefaultsIfNeeded()``'s call site) closes
  /// the far more common case — joining an *existing* account, where the pull
  /// materializes the account's real Today before the local-absence check
  /// ever runs — but it cannot close the fully-offline-both-fresh-devices
  /// race. That residual window is DO-113-style follow-up: closing it for
  /// real needs either a create-only-if-absent server upsert (reject a
  /// duplicate create at a live id instead of overwriting) or a genuine merge
  /// policy for this entity family, neither of which this client-side guard
  /// can provide alone.
  public static func seedIfNeeded() throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database

    let presetExists = try database.read { db in
      try PresetRecord.find(Preset.todayID.rawValue).fetchOne(db) != nil
    }
    if !presetExists { try databaseClient.enqueue(.create(Preset.today)) }

    for option in EnergyOption.shippedDefaults {
      let optionExists = try database.read { db in
        try EnergyOptionRecord.find(option.id.rawValue).fetchOne(db) != nil
      }
      if !optionExists { try databaseClient.enqueue(.create(option)) }
    }
  }

  // MARK: - DO-110: reset a seeded entity to its shipped default

  /// Restore a preset's name/view/sort-index fields back to its shipped
  /// default (``ViewSpec/Preset/shippedDefaults``) via `setFields` writes —
  /// never delete+recreate, which would mint a fresh row identity (breaking
  /// anything that reasoned about the old one mid-flight) purely to undo an
  /// edit that `setFields` already undoes directly. A no-op if `id` doesn't
  /// name a shipped default, isn't live locally (nothing to reset), or
  /// already matches the shipped default (nothing changed, so no empty
  /// mutation is written). Cannot un-delete a tombstoned row — a deliberate
  /// consequence of reset being "just" `setFields`, which every fold already
  /// drops against a tombstoned entity; resurrecting a deleted seeded row is
  /// exactly the behavior DO-114's seeding rule refuses, and reset must not
  /// smuggle it back in through a side door.
  public static func resetPresetToDefault(_ id: EntityID<Preset>) throws {
    guard let shipped = Preset.shippedDefaults.first(where: { $0.id == id }) else { return }
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database

    let current = try database.read { db -> Preset? in
      guard let record = try PresetRecord.find(id.rawValue).fetchOne(db), !record.tombstoned else {
        return nil
      }
      return record.preset
    }
    guard let current else { return }
    let changes = presetFieldChanges(from: current, to: shipped)
    guard !changes.isEmpty else { return }
    try databaseClient.enqueue(.setPresetFields(id, changes))
  }

  /// Restore an energy option's name/sort-index fields back to its shipped
  /// default (``SharedModels/EnergyOption/shippedDefaults``) — mirrors
  /// ``resetPresetToDefault(_:)`` exactly, including its no-op conditions and
  /// its refusal to resurrect a tombstoned row.
  public static func resetEnergyOptionToDefault(_ id: EntityID<EnergyOption>) throws {
    guard let shipped = EnergyOption.shippedDefaults.first(where: { $0.id == id }) else { return }
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database

    let current = try database.read { db -> EnergyOption? in
      guard let record = try EnergyOptionRecord.find(id.rawValue).fetchOne(db), !record.tombstoned
      else { return nil }
      return record.energyOption
    }
    guard let current else { return }
    let changes = energyOptionFieldChanges(from: current, to: shipped)
    guard !changes.isEmpty else { return }
    try databaseClient.enqueue(.setEnergyOptionFields(id, changes))
  }

  /// The field-level diff (DO-110) that turns `current` into `shipped` — only
  /// the fields that actually differ, so a preset that's already at its
  /// default produces an empty (and therefore skipped) change set instead of
  /// a no-op mutation cluttering the log.
  private static func presetFieldChanges(from current: Preset, to shipped: Preset) -> [FieldChange]
  {
    var changes: [FieldChange] = []
    if current.name != shipped.name { changes.append(.presetName(shipped.name)) }
    if current.view != shipped.view { changes.append(.presetView(shipped.view)) }
    if current.sortIndex != shipped.sortIndex {
      changes.append(.presetSortIndex(shipped.sortIndex))
    }
    return changes
  }

  /// The field-level diff (DO-110) that turns `current` into `shipped` —
  /// mirrors ``presetFieldChanges(from:to:)``. `createdAt` is never diffed:
  /// it has no `FieldChange` case (it's create-only), so reset can't touch it
  /// even if a caller wanted it to.
  private static func energyOptionFieldChanges(from current: EnergyOption, to shipped: EnergyOption)
    -> [FieldChange]
  {
    var changes: [FieldChange] = []
    if current.name != shipped.name { changes.append(.energyOptionName(shipped.name)) }
    if current.sortIndex != shipped.sortIndex {
      changes.append(.energyOptionSortIndex(shipped.sortIndex))
    }
    return changes
  }
}
