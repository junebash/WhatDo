// SeedDefaults
//
// DO-114: seed-on-first-run for the synced "seeded entity" config — the
// Today preset (DO-35/DO-99) and the default High/Medium/Low energy options
// (DO-52). A fresh store (first launch, or any store that hasn't yet folded
// these well-known ids in) needs both to exist before the app is genuinely
// usable: without a Today preset there is no default Engage view, and
// without energy options ``AppFeature/ActionFieldsModel``'s energy picker
// shows its explicit "No energy levels configured yet" empty state.
//
// Seeding runs through the exact same optimistic-write path
// (``DatabaseClient/enqueue``) any user-initiated create uses, so a seeded
// row materializes immediately and rides the outbox to sync like any other
// entity — there is no separate "seed" wire format or server-side notion of
// a seeded row.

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
}
