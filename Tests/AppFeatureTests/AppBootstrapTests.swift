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

  @Test(
    "a second start() arriving while the first is still resolving is a reentrancy no-op, not a second independent resolve"
  ) func concurrentStartDuringResolveIsReentrancySafe() async {
    @Dependency(\.defaultDatabase) var database
    let resolveCallCount = LockIsolated(0)
    // Never actually resumes on its own — this test only cares what happens
    // *before* the first `start()`'s resolve completes, so parking the
    // detached background resolve indefinitely (rather than a real sleep)
    // keeps the first call in flight (still `.loading`) for the entire test.
    // `AppBootstrapModel` abandons rather than awaits a losing/parked
    // resolve task (see `resolveRacingTimeout`'s doc), so this never hangs
    // the suite.
    let (parked, _) = AsyncStream<Void>.makeStream()

    let bootstrap = AppBootstrap(
      resolveLiveDatabase: {
        resolveCallCount.withValue { $0 += 1 }
        for await _ in parked {}
        return database
      }, installLive: { _ in }, installFallback: {})
    let model = AppBootstrapModel(bootstrap: bootstrap, timeout: .seconds(3600))

    // Fire-and-forget: both `start()` calls run on `@MainActor`, which
    // serializes their synchronous prefixes — the first's `hasStarted = true`
    // (set before its only `await`, on the still-parked resolve) is
    // guaranteed to land before the second's guard check runs, exactly the
    // ordering a settled-state-only guard (`state == .loading`, which
    // doesn't change until the resolve *completes*) would get wrong. Not
    // awaited: the first call never returns within this test.
    Task { await model.start() }
    Task { await model.start() }
    // A short real wait — not for correctness of the guard itself (that's
    // guaranteed by `@MainActor` serialization, above), but to give
    // `resolveLiveDatabase`'s detached background work a chance to actually
    // run and record its call before this asserts on the count.
    try? await Task.sleep(for: .milliseconds(200))

    // A reentrancy-safe `start()` lets exactly one resolve begin; the old
    // settled-state-only guard would let the second call through too (state
    // is still `.loading` at the moment it checks, since the first hasn't
    // resolved yet), doubling this count.
    #expect(resolveCallCount.value == 1)
    #expect(model.state.isLoading)
  }
}

extension AppBootstrapModel.State {
  fileprivate var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}
