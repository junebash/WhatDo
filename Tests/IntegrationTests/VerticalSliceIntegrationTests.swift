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
    databasePath: String, baseURL: URL, operation: @MainActor @Sendable () async throws -> T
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
    .enabled(if: baseURL != nil)) func fullLoop() async throws
  {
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
}
