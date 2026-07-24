import ApiClient
import AppFeature
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing
import ViewSpec

@testable import DatabaseClient
@testable import ListFeature

// The §8.11 acceptance loop, driven end-to-end against a *live* server process
// (real Hummingbird + real Postgres), not the mock/in-memory stack the other
// suites use. It proves the whole vertical slice: an action created on the
// client syncs through the append-only, server-ordered mutation log, persists,
// reloads on relaunch, appears on a second client, and stays urgency-sorted
// with a user-set coefficient.
//
// This suite is opt-in: it only runs when `WHATDO_INTEGRATION_SERVER` names a
// reachable base URL (e.g. `http://127.0.0.1:8080`, what `just run-server`
// binds). Without it, `swift test` skips the suite so CI stays green with no
// server. Drive it with the `just verify-slice` recipe, which brings up the
// database, boots the server, and runs this suite.
//
// Because the server log is append-only and shared, every entity here is minted
// with real (random) UUIDs and titles tagged with a per-run token, so re-runs
// never collide and assertions filter to just this run's actions. `just
// verify-slice` resets the database first so a clean run also proves the
// Postgres side exactly.
@MainActor @Suite("Vertical slice — live server integration") struct VerticalSliceIntegrationTests {
  /// The live server's base URL, or `nil` when the integration env var is unset
  /// (in which case the suite is skipped). `nonisolated` so the `.enabled(if:)`
  /// trait can read it from outside the suite's `@MainActor` isolation.
  nonisolated static var baseURL: URL? {
    guard let raw = ProcessInfo.processInfo.environment["WHATDO_INTEGRATION_SERVER"],
      let url = URL(string: raw)
    else { return nil }
    return url
  }

  /// Install the *live* client stack — an on-disk SQLite store at an explicit,
  /// reopenable path, plus an `ApiClient` pointed at the running server — and
  /// run `operation` inside it. `uuid`/`date` are pinned to live generators
  /// (not the deterministic test defaults) so entities get unique ids and
  /// monotonic timestamps, which the append-only server log requires.
  func withClientStack<T>(
    databasePath: String,
    baseURL: URL,
    operation: @MainActor @Sendable () async throws -> T
  ) async throws -> T {
    try await withDependencies {
      $0.uuid = UUIDGenerator { UUID() }
      $0.date = DateGenerator { Date() }
      // ListModel schedules debounced auto-syncs and banner dismissals on the
      // continuous clock; use the real one here (the debounce interval far
      // exceeds the test's runtime, so explicit `sync()` calls stay in charge).
      $0.continuousClock = ContinuousClock()
      let database = try DatabasePool(path: databasePath)
      try WhatDoDatabase.migrator().migrate(database)
      $0.defaultDatabase = database
      $0.apiClient = .live(baseURL: baseURL)
      $0.databaseClient = .live
      $0.syncEngine = .live
    } operation: {
      try await operation()
    }
  }

  @Test(
    "create → sync → Postgres → relaunch reload → second client, urgency-sorted throughout",
    .enabled(if: baseURL != nil)
  ) func fullLoop() async throws {
    let baseURL = try #require(Self.baseURL)
    let runToken = String(UUID().uuidString.prefix(8))
    let lowTitle = "Low [\(runToken)]"
    let highTitle = "High [\(runToken)]"
    let dbPathA = "\(NSTemporaryDirectory())whatdo-integration-A-\(runToken).db"
    let dbPathB = "\(NSTemporaryDirectory())whatdo-integration-B-\(runToken).db"

    // Titles of *this run's* actions, in current urgency order — filtering out
    // any actions left in the shared server log by earlier runs.
    func myOrder(_ model: AppModel) -> [String] {
      model.list.engageActions.map(\.title).filter { $0.contains(runToken) }
    }

    // ---------------------------------------------------------------------
    // Instance A — create actions, tune a coefficient, and sync to the server.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathA, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.databaseClient) var databaseClient

      let model = AppModel()

      // (1) Create two actions — they appear in the engage list immediately.
      model.list.newActionTitle = lowTitle
      model.list.addAction()
      model.list.newActionTitle = highTitle
      model.list.addAction()
      try await model.list.load()
      #expect(Set(myOrder(model)) == [lowTitle, highTitle])

      // Push the two creates first so the server has the entities before any
      // field write references them (the append-only log rejects a set-fields
      // that races ahead of its create).
      let createOutcome = try await syncEngine.sync()
      #expect(createOutcome.accepted == 2)
      #expect(createOutcome.rejections.isEmpty)

      // Give them distinct priorities. Ages are ~equal (created together), so
      // with the default coefficients (high = 6 > low = 1) high ranks first.
      let low = try #require(model.list.engageActions.first { $0.title == lowTitle })
      let high = try #require(model.list.engageActions.first { $0.title == highTitle })
      model.list.setPriority(.low, for: low)
      model.list.setPriority(.high, for: high)
      try await model.list.load()
      #expect(myOrder(model) == [highTitle, lowTitle])

      let priorityOutcome = try await syncEngine.sync()
      #expect(priorityOutcome.accepted == 2)
      #expect(priorityOutcome.rejections.isEmpty)

      // (2) The user bumps the low-priority coefficient above high's — the
      // engage list reorders by urgency (low now outweighs high).
      model.list.setCoefficient(.low, to: 100)
      try await model.list.load()
      #expect(myOrder(model) == [lowTitle, highTitle])

      let coefficientOutcome = try await syncEngine.sync()
      #expect(coefficientOutcome.accepted == 1)
      #expect(coefficientOutcome.rejections.isEmpty)

      // Everything the client minted has been accepted and cleared from the
      // outbox — the server now holds the authoritative log.
      #expect(try databaseClient.pendingMutations().isEmpty)
    }

    // ---------------------------------------------------------------------
    // Second client — a brand-new store that has never seen these writes.
    // Syncing pulls and replays the server log, proving the server is the
    // source of truth (steps 4 & 5): the actions reload with their reordered,
    // urgency-sorted state preserved.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathB, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine

      let model = AppModel()
      let outcome = try await syncEngine.sync()
      #expect(outcome.pulled >= 5)  // 2 creates + 2 priorities + 1 coefficient (+ prior runs)
      #expect(outcome.rejections.isEmpty)
      try await model.list.load()

      #expect(myOrder(model) == [lowTitle, highTitle])
    }

    // ---------------------------------------------------------------------
    // Relaunch — reopen instance A's *same* on-disk store. State reloads from
    // the local materialized projection with the urgency order intact, with no
    // further server round-trip needed.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathA, baseURL: baseURL) {
      let model = AppModel()
      try await model.list.load()
      #expect(myOrder(model) == [lowTitle, highTitle])
    }

    // Clean up this run's temporary stores.
    for path in [dbPathA, dbPathB] {
      for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: path + suffix)
      }
    }
  }

  /// DO-86: the P7 scalar-field batch (DO-83/84/85) round-trips through the
  /// real push → order → pull loop the same way the slice's original fields
  /// do above — this is the "through `just verify-slice` across two clients"
  /// half of each of those tickets' done-whens, which a local-only test can't
  /// prove (the reference `WorldState`/`DatabaseClient` fold coverage lives in
  /// `SharedMutationsTests`/`DatabaseClientTests`; this is the one place the
  /// server's Postgres fold for these fields gets exercised end-to-end).
  ///
  /// Asserted by fetching the materialized rows **by id** on client B, not by
  /// reading through `AppModel.list.engageActions` — the engage projection is
  /// a *visibility*-filtered view (and will become more so once DO-41/42
  /// land), so coupling this assertion to it would make the test fragile to
  /// unrelated engage work. `deferDate` is deliberately set in the past for
  /// the same reason: a future defer date is exactly the kind of value a
  /// later availability gate would hide.
  @Test(
    "P7 scalar fields (dates, timeAvailable, node coefficient) round-trip push → pull across two live clients",
    .enabled(if: baseURL != nil)
  ) func scalarFieldsRoundTrip() async throws {
    let baseURL = try #require(Self.baseURL)
    let runToken = String(UUID().uuidString.prefix(8))
    let dbPathA = "\(NSTemporaryDirectory())whatdo-integration-scalars-A-\(runToken).db"
    let dbPathB = "\(NSTemporaryDirectory())whatdo-integration-scalars-B-\(runToken).db"

    // Whole-second dates: `JSONEncoder.whatDo`'s ISO-8601 wire format round-trips
    // millisecond precision, but this test's oracle is equality after a real
    // Postgres `timestamptz` hop — pinning to whole seconds keeps every layer
    // (wire, SQLite `TEXT`, Postgres `timestamptz`) agreeing exactly. This
    // includes `createdAt`: left at its live `Date()` default it would carry
    // sub-second precision into the full-entity `#expect` below and fail on
    // the millisecond truncation alone, unrelated to anything this test
    // actually means to prove (see `SharedModelsTests`'s identical note).
    let createdAt = Date(timeIntervalSince1970: 1_699_000_000)
    let due = Date(timeIntervalSince1970: 1_700_100_000)
    let pastDefer = Date(timeIntervalSince1970: 1_600_000_000)
    let planned = Date(timeIntervalSince1970: 1_700_050_000)
    let timeAvailable = 1_800
    let coefficient = 2.5
    // Distinct from `coefficient` so a column-order slip in either
    // `decodeProject`/`decodeArea` (or a copy-paste that reads the wrong
    // row's value) would show up as a mismatch rather than a lucky match.
    let areaCoefficient = 1.75

    // Minted outside `withClientStack`'s scope (it needs to exist before either
    // client stands up, to be shared across both closures below), so `.uuid`
    // needs its own explicit override here — the entity initializers' `id: =
    // .generate()` defaults go through `@Dependency(\.uuid)` (see
    // `SharedUtilities/EntityID.swift`), which has no test implementation and
    // fails outside any `withDependencies` scope.
    let (area, project, action) = withDependencies {
      $0.uuid = UUIDGenerator { UUID() }
    } operation: { () -> (Area, Project, Action) in
      let area = Area(title: "P7 scalars area [\(runToken)]", createdAt: createdAt)
      let project = Project(title: "P7 scalars container [\(runToken)]", createdAt: createdAt)
      let action = Action(
        title: "P7 scalars action [\(runToken)]",
        status: .toDo,
        parent: .project(project.id),
        createdAt: createdAt
      )
      return (area, project, action)
    }

    // ---------------------------------------------------------------------
    // Instance A — create a project and an action, set every P7 scalar field,
    // and push.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathA, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.databaseClient) var databaseClient

      try databaseClient.enqueue(.create(area))
      try databaseClient.enqueue(.create(project))
      try databaseClient.enqueue(.create(action))
      try databaseClient.enqueue(
        .setActionFields(
          action.id,
          [
            .dueDate(due), .deferDate(pastDefer), .plannedDate(planned),
            .timeAvailable(timeAvailable),
          ]
        )
      )
      try databaseClient.enqueue(
        .setProjectFields(project.id, [.projectUrgencyCoefficient(coefficient)])
      )
      try databaseClient.enqueue(
        .setAreaFields(area.id, [.areaUrgencyCoefficient(areaCoefficient)])
      )

      let outcome = try await syncEngine.sync()
      #expect(outcome.accepted == 6)
      #expect(outcome.rejections.isEmpty)
      #expect(try databaseClient.pendingMutations().isEmpty)
    }

    // ---------------------------------------------------------------------
    // Second client — a brand-new store pulls the server-ordered log and
    // must materialize every scalar field identically.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathB, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.defaultDatabase) var database

      let outcome = try await syncEngine.sync()
      #expect(outcome.rejections.isEmpty)

      // The action as client B should materialize it: identical to what A
      // created, plus the four scalar fields A wrote in a second mutation.
      // Compared as the whole entity (not field-by-field) so a regression in
      // any field A set — or one this test forgot to set — shows up here.
      var expectedAction = action
      expectedAction.dueDate = due
      expectedAction.deferDate = pastDefer
      expectedAction.plannedDate = planned
      expectedAction.timeAvailable = timeAvailable

      let pulledAction = try await database.read {
        try ActionRecord.where { $0.id.eq(action.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledAction?.action == expectedAction)

      let pulledProject = try await database.read {
        try ProjectRecord.where { $0.id.eq(project.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledProject?.project.urgencyCoefficient == coefficient)

      // The area analogue: exercises `PostgresMutationStore`'s area-specific
      // `insertArea`/`applyAreaField(.urgencyCoefficient:)`/`decodeArea` path,
      // which is distinct SQL from the project path asserted above and
      // otherwise has zero live-Postgres coverage (only the in-memory store
      // and local SQLite exercise it).
      let pulledArea = try await database.read {
        try AreaRecord.where { $0.id.eq(area.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledArea?.area.urgencyCoefficient == areaCoefficient)
    }

    // Clean up this run's temporary stores.
    for path in [dbPathA, dbPathB] {
      for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: path + suffix)
      }
    }
  }

  /// DO-88: proves the P8 domain-batch-B entities (DO-53 tags, DO-52 energy
  /// options, DO-51 blocks links) round-trip through the real push → order →
  /// pull loop **as create/delete mutations, never as array overwrites** —
  /// the specific PRD §8.1 membership-loss trap every one of those tickets
  /// calls out. Each phase alternates between two live clients so the
  /// assertion is genuinely "synced to a second device," not just "survived
  /// a local write":
  ///
  /// 1. **Tag assignment**: A creates a tag and an action and tags it (a
  ///    `createTagMembership`); B pulls and sees the tag applied. A then
  ///    untags (a `deleteTagMembership`); B pulls again and sees it gone.
  ///    Round-tripping through two *separate* mutations (not a rewritten
  ///    `tagIDs` array) is exactly what defeats the membership-loss trap.
  /// 2. **Energy-option reorder**: A creates three options, then reorders
  ///    them via `setEnergyOptionFields`' `sortIndex` (a per-row field write,
  ///    not a rewritten order array); B pulls and reads the new order back.
  /// 3. **Blocks link**: A creates a `blocksLink` between a project and an
  ///    action; B pulls and sees the link (with its typed endpoints intact).
  ///    A then deletes it; B pulls again and sees it gone.
  ///
  /// The DO-51 "done when" type-level proof — that an Area `blocks` endpoint
  /// fails to *compile* — is a compile-time property, not something a live
  /// integration test can exercise; it lives in
  /// `SharedModelsTests.blocksEndpointIsRestrictedToProjectAndAction()`
  /// (a commented illegal construction plus a no-`default:` exhaustive
  /// switch that would itself stop compiling if `BlocksEndpoint` ever grew
  /// an `.area` case).
  @Test(
    "DO-88: tag assignment, an energy-option reorder, and a blocks link round-trip live as create/delete mutations across two clients",
    .enabled(if: baseURL != nil)
  ) func linkAndOptionSetEntitiesRoundTrip() async throws {
    let baseURL = try #require(Self.baseURL)
    let runToken = String(UUID().uuidString.prefix(8))
    let dbPathA = "\(NSTemporaryDirectory())whatdo-integration-links-A-\(runToken).db"
    let dbPathB = "\(NSTemporaryDirectory())whatdo-integration-links-B-\(runToken).db"

    // Minted outside `withClientStack`'s scope (needs to exist before either
    // client stands up, to be shared across both closures), so `.uuid` needs
    // its own explicit override here — see `scalarFieldsRoundTrip`'s
    // identical note. Every `createdAt` is pinned to a whole second for the
    // same reason `scalarFieldsRoundTrip` pins its dates: the wire format's
    // ISO-8601 encoding round-trips millisecond precision, but a live
    // `Date()`'s sub-millisecond precision does not survive the Postgres
    // `timestamptz` hop byte-for-byte, which would fail this test's
    // whole-value `#expect(pulled == original)` equalities on a component
    // this test never means to exercise.
    let pinnedCreatedAt = Date(timeIntervalSince1970: 1_700_200_000)
    let (tag, taggedAction, membership, blocker, blocked, link, high, medium, low) =
      withDependencies {
        $0.uuid = UUIDGenerator { UUID() }
      } operation: {
        () -> (
          SharedModels.Tag, Action, TagMembership, Project, Action, BlocksLink, EnergyOption,
          EnergyOption, EnergyOption
        ) in
        let tag = SharedModels.Tag(name: "@errands [\(runToken)]", createdAt: pinnedCreatedAt)
        let taggedAction = Action(title: "Renew passport [\(runToken)]", createdAt: pinnedCreatedAt)
        let membership = TagMembership(
          actionID: taggedAction.id,
          tagID: tag.id,
          createdAt: pinnedCreatedAt
        )
        let blocker = Project(title: "Ship v1 [\(runToken)]", createdAt: pinnedCreatedAt)
        let blocked = Action(title: "Write launch email [\(runToken)]", createdAt: pinnedCreatedAt)
        let link = BlocksLink(
          from: .project(blocker.id),
          to: .action(blocked.id),
          createdAt: pinnedCreatedAt
        )
        let high = EnergyOption(
          name: "High [\(runToken)]",
          sortIndex: 0,
          createdAt: pinnedCreatedAt
        )
        let medium = EnergyOption(
          name: "Medium [\(runToken)]",
          sortIndex: 1,
          createdAt: pinnedCreatedAt
        )
        let low = EnergyOption(name: "Low [\(runToken)]", sortIndex: 2, createdAt: pinnedCreatedAt)
        return (tag, taggedAction, membership, blocker, blocked, link, high, medium, low)
      }

    // ---------------------------------------------------------------------
    // Instance A — create everything, tag the action, link the block, and
    // push. Reordering the energy options happens in a later phase so B's
    // first pull can assert the *original* order before the reorder lands.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathA, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.databaseClient) var databaseClient

      try databaseClient.enqueue(.create(tag))
      try databaseClient.enqueue(.create(taggedAction))
      try databaseClient.enqueue(.create(membership))
      try databaseClient.enqueue(.create(blocker))
      try databaseClient.enqueue(.create(blocked))
      try databaseClient.enqueue(.create(link))
      try databaseClient.enqueue(.create(high))
      try databaseClient.enqueue(.create(medium))
      try databaseClient.enqueue(.create(low))

      let outcome = try await syncEngine.sync()
      #expect(outcome.accepted == 9)
      #expect(outcome.rejections.isEmpty)
      #expect(try databaseClient.pendingMutations().isEmpty)
    }

    // ---------------------------------------------------------------------
    // Instance B — a brand-new store pulls the server-ordered log. Asserts
    // the tag is applied, the blocks link's typed endpoints materialized
    // correctly, and the energy options read back in their created order.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathB, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.defaultDatabase) var database

      let outcome = try await syncEngine.sync()
      #expect(outcome.rejections.isEmpty)

      let memberships = try await database.read {
        try TagMembershipRecord.live.where { $0.actionID.eq(taggedAction.id.rawValue) }.fetchAll($0)
      }
      #expect(memberships.map(\.membership) == [membership])

      let pulledLink = try await database.read {
        try BlocksLinkRecord.where { $0.id.eq(link.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledLink?.link == link)

      let options = try await database.read { try EnergyOptionRecord.live.fetchAll($0) }
      let ourOptions = options.filter { $0.name.contains(runToken) }
      #expect(ourOptions.map(\.name) == [high.name, medium.name, low.name])
    }

    // ---------------------------------------------------------------------
    // Instance A again — untag the action (delete, not an array rewrite),
    // delete the blocks link, and reorder the energy options by writing each
    // row's `sortIndex` individually (again: field writes, not a rewritten
    // order array).
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathA, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.databaseClient) var databaseClient

      try databaseClient.enqueue(.deleteTagMembership(membership.id))
      try databaseClient.enqueue(.deleteBlocksLink(link.id))
      // Reverse the order: High moves to the back, Low to the front.
      try databaseClient.enqueue(.setEnergyOptionFields(high.id, [.energyOptionSortIndex(2)]))
      try databaseClient.enqueue(.setEnergyOptionFields(low.id, [.energyOptionSortIndex(0)]))

      let outcome = try await syncEngine.sync()
      #expect(outcome.accepted == 4)
      #expect(outcome.rejections.isEmpty)
    }

    // ---------------------------------------------------------------------
    // Instance B, pulling again — the untag and unlink are terminal deletes,
    // and the reorder shows up as each option's individually-updated
    // `sortIndex`, not a wholesale order-array replacement.
    // ---------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathB, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.defaultDatabase) var database

      let outcome = try await syncEngine.sync()
      #expect(outcome.rejections.isEmpty)

      let memberships = try await database.read {
        try TagMembershipRecord.live.where { $0.actionID.eq(taggedAction.id.rawValue) }.fetchAll($0)
      }
      #expect(memberships.isEmpty)

      let pulledLink = try await database.read {
        try BlocksLinkRecord.live.where { $0.id.eq(link.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledLink == nil)

      let options = try await database.read { try EnergyOptionRecord.live.fetchAll($0) }
      let ourOptions = options.filter { $0.name.contains(runToken) }
      #expect(ourOptions.map(\.name) == [low.name, medium.name, high.name])
    }

    // Clean up this run's temporary stores.
    for path in [dbPathA, dbPathB] {
      for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: path + suffix)
      }
    }
  }

  /// DO-35: presets sync as their own entity — create, rename/re-point-at-a-
  /// new-``ViewSpec/ViewSpec``/reorder, and delete round-trip live across two
  /// clients, mirroring `linkAndOptionSetEntitiesRoundTrip()`'s two-client
  /// shape for DO-88's entities. The embedded `ViewSpec` is asserted whole
  /// (not field-by-field) so a Postgres `jsonb` round-trip regression on any
  /// of its nested fields — filter, sort, grouping, display mode,
  /// include-inbox, limit — would show up here, not just in the unit-level
  /// `ServerDatabasePostgresTests` coverage of the same path.
  @Test(
    "DO-35: a preset's create, rename + re-pointed ViewSpec + reorder, and delete round-trip live across two clients",
    .enabled(if: baseURL != nil)
  ) func presetsRoundTrip() async throws {
    let baseURL = try #require(Self.baseURL)
    let runToken = String(UUID().uuidString.prefix(8))
    let dbPathA = "\(NSTemporaryDirectory())whatdo-integration-presets-A-\(runToken).db"
    let dbPathB = "\(NSTemporaryDirectory())whatdo-integration-presets-B-\(runToken).db"

    let (keep, doomed) = withDependencies {
      $0.uuid = UUIDGenerator { UUID() }
    } operation: { () -> (Preset, Preset) in
      let keep = Preset(name: "Today [\(runToken)]", view: .today, sortIndex: 0, isSeeded: true)
      let doomed = Preset(name: "Scratch [\(runToken)]", view: ViewSpec(), sortIndex: 1)
      return (keep, doomed)
    }
    let newView = ViewSpec(
      filter: ViewFilter(match: .any, conditions: [.due(.isOnOrBefore(.today))]),
      includeInbox: false,
      limit: .top(5)
    )

    // -----------------------------------------------------------------------
    // Instance A — create both presets and push.
    // -----------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathA, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.databaseClient) var databaseClient

      try databaseClient.enqueue(.create(keep))
      try databaseClient.enqueue(.create(doomed))

      let outcome = try await syncEngine.sync()
      #expect(outcome.accepted == 2)
      #expect(outcome.rejections.isEmpty)
      #expect(try databaseClient.pendingMutations().isEmpty)
    }

    // -----------------------------------------------------------------------
    // Instance B — a brand-new store pulls the server-ordered log and
    // materializes both presets, `view`/`isSeeded` included.
    // -----------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathB, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.defaultDatabase) var database

      let outcome = try await syncEngine.sync()
      #expect(outcome.rejections.isEmpty)

      let pulledKeep = try await database.read {
        try PresetRecord.where { $0.id.eq(keep.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledKeep?.preset == keep)

      let pulledDoomed = try await database.read {
        try PresetRecord.where { $0.id.eq(doomed.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledDoomed?.preset == doomed)
    }

    // -----------------------------------------------------------------------
    // Instance A again — rename `keep`, re-point it at a different
    // `ViewSpec`, reorder it, and delete `doomed` outright (never an array
    // rewrite — a real tombstone on its own row).
    // -----------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathA, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.databaseClient) var databaseClient

      try databaseClient.enqueue(
        .setPresetFields(
          keep.id,
          [.presetName("Today (renamed) [\(runToken)]"), .presetView(newView), .presetSortIndex(3)]
        )
      )
      try databaseClient.enqueue(.deletePreset(doomed.id))

      let outcome = try await syncEngine.sync()
      #expect(outcome.accepted == 2)
      #expect(outcome.rejections.isEmpty)
    }

    // -----------------------------------------------------------------------
    // Instance B, pulling again — the rename/re-point/reorder show up as
    // per-field writes on the same row, and `doomed` is a terminal tombstone
    // (gone from `PresetRecord.live`, not merely absent from some array).
    // -----------------------------------------------------------------------
    try await withClientStack(databasePath: dbPathB, baseURL: baseURL) {
      @Dependency(\.syncEngine) var syncEngine
      @Dependency(\.defaultDatabase) var database

      let outcome = try await syncEngine.sync()
      #expect(outcome.rejections.isEmpty)

      let pulledKeep = try await database.read {
        try PresetRecord.where { $0.id.eq(keep.id.rawValue) }.fetchOne($0)
      }
      #expect(pulledKeep?.name == "Today (renamed) [\(runToken)]")
      #expect(pulledKeep?.view == newView)
      #expect(pulledKeep?.sortIndex == 3)
      #expect(pulledKeep?.isSeeded == true)

      let liveDoomed = try await database.read {
        try PresetRecord.live.where { $0.id.eq(doomed.id.rawValue) }.fetchOne($0)
      }
      #expect(liveDoomed == nil)
    }

    // Clean up this run's temporary stores.
    for path in [dbPathA, dbPathB] {
      for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: path + suffix)
      }
    }
  }
}
