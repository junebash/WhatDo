import Clocks
import DatabaseClient
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import AppFeature

/// DO-117: the launch state machine. These exercise the *pure* transitions —
/// `loading → ready / degraded` — against an injected `open` that succeeds,
/// throws, or hangs. The real App-Group stall is a system API, not stubbing
/// territory, so it is never reproduced here; the seams stand in for it.
///
/// `installLive`/`installFallback` are no-ops in these tests: the suite's
/// scoped `bootstrapDatabase()` already installs an in-memory store, so the
/// `AppModel` each transition builds resolves against it — there is no global
/// `prepareDependencies` install to exercise (that path is shell-only and
/// hand-verified).
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependency(\.continuousClock, TestClock()), .dependencies { try $0.bootstrapDatabase() })
struct AppBootstrapTests {
  @Test("a store that resolves in time settles into ready, with no persistence warning")
  func resolvingStoreSettlesReady() async {
    @Dependency(\.defaultDatabase) var database

    let bootstrap = AppBootstrap(
      resolveLiveDatabase: { database }, installLive: { _ in },
      installFallback: { Issue.record("fallback must not run when the store resolves") })
    let model = AppBootstrapModel(bootstrap: bootstrap, timeout: .seconds(8))

    await model.start()

    guard case .ready(let appModel) = model.state else {
      Issue.record("expected .ready, got \(model.state)")
      return
    }
    #expect(appModel.persistenceWarning == nil)
    #expect(model.appModel === appModel)
  }

  @Test("an open that throws settles into degraded with the persistence warning")
  func throwingOpenSettlesDegraded() async {
    struct OpenFailed: Error {}

    let bootstrap = AppBootstrap(
      resolveLiveDatabase: { throw OpenFailed() },
      installLive: { _ in Issue.record("live install must not run when the store fails") },
      installFallback: {})
    let model = AppBootstrapModel(bootstrap: bootstrap, timeout: .seconds(8))

    await model.start()

    guard case .degraded(let appModel) = model.state else {
      Issue.record("expected .degraded, got \(model.state)")
      return
    }
    #expect(appModel.persistenceWarning == AppBootstrapModel.degradedWarning)
  }

  @Test("an open that never resolves times out into the degraded in-memory state")
  func hangingOpenTimesOutToDegraded() async {
    let clock = TestClock()
    await withDependencies {
      $0.continuousClock = clock
    } operation: {
      let bootstrap = AppBootstrap(
        resolveLiveDatabase: {
          // Never resolves within the test — a real (non-`TestClock`) sleep, so
          // running the injected `TestClock` fires only the bootstrap timeout,
          // not this. Cancelled once the timeout wins.
          try await Task.sleep(for: .seconds(3600))
          throw CancellationError()
        }, installLive: { _ in Issue.record("live install must not run on timeout") },
        installFallback: {})
      let model = AppBootstrapModel(bootstrap: bootstrap, timeout: .seconds(8))

      let started = Task { await model.start() }
      // Fire the (only) scheduled sleep: the 8s bootstrap timeout.
      await clock.run()
      await started.value

      guard case .degraded(let appModel) = model.state else {
        Issue.record("expected .degraded, got \(model.state)")
        return
      }
      #expect(appModel.persistenceWarning == AppBootstrapModel.degradedWarning)
    }
  }

  @Test("start is idempotent once launch has settled") func startIsIdempotent() async {
    @Dependency(\.defaultDatabase) var database
    let fallbackRuns = LockIsolated(0)

    let bootstrap = AppBootstrap(
      resolveLiveDatabase: { database }, installLive: { _ in },
      installFallback: { fallbackRuns.withValue { $0 += 1 } })
    let model = AppBootstrapModel(bootstrap: bootstrap, timeout: .seconds(8))

    await model.start()
    let settled = model.appModel
    await model.start()

    // The second call is a no-op: same model, and it never fell through to a
    // second (fallback) resolution.
    #expect(model.appModel === settled)
    #expect(fallbackRuns.value == 0)
  }

  @Test("a degraded model neither syncs nor seeds — the throwaway store is never pushed")
  func degradedModelDoesNotSyncOrSeed() async throws {
    @Dependency(\.databaseClient) var databaseClient

    // A degraded model carries a persistenceWarning; syncThenSeedOnActivate must
    // short-circuit, so seeding never queues a default create into the outbox.
    let model = AppModel(persistenceWarning: AppBootstrapModel.degradedWarning)
    await model.syncThenSeedOnActivate()

    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("the persistence warning takes banner precedence; a live model shows no banner at launch")
  func persistenceWarningDrivesBanner() {
    #expect(AppModel(persistenceWarning: "temporary mode").bannerMessage == "temporary mode")
    #expect(AppModel().bannerMessage == nil)
  }
}
