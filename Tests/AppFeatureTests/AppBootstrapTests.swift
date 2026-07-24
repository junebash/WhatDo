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
  .dependency(\.continuousClock, TestClock()),
  .dependencies { try $0.bootstrapDatabase() },
  .timeLimit(.minutes(1))
) struct AppBootstrapTests {
  @Test("a store that resolves in time settles into ready, with no persistence warning")
  func resolvingStoreSettlesReady() async {
    @Dependency(\.defaultDatabase) var database

    let bootstrap = AppBootstrap(
      resolveLiveDatabase: { database },
      installLive: { _ in },
      installFallback: { Issue.record("fallback must not run when the store resolves") }
    )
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
      installFallback: {}
    )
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
    let (entered, enteredContinuation) = AsyncStream<Void>.makeStream()
    await withDependencies {
      $0.continuousClock = clock
    } operation: {
      let bootstrap = AppBootstrap(
        resolveLiveDatabase: {
          enteredContinuation.yield(())
          // Never resolves within the test — a real (non-`TestClock`) sleep, so
          // advancing the injected `TestClock` fires only the bootstrap timeout,
          // not this. Cancelled once the timeout wins.
          try await Task.sleep(for: .seconds(3600))
          throw CancellationError()
        },
        installLive: { _ in Issue.record("live install must not run on timeout") },
        installFallback: {}
      )
      let model = AppBootstrapModel(bootstrap: bootstrap, timeout: .seconds(8))

      let started = Task { await model.start() }
      // `clock.run()` is NOT safe here: it gives up after 500ms of *real* time
      // if no sleep is scheduled yet, and `started` needs main-actor time to
      // reach the point where the timeout's sleep gets scheduled — under
      // parallel-suite load that lost race parked the timeout on a clock
      // nobody would ever advance again (the DO-24 starvation class; observed
      // as this exact test wedging in Xcode's parallel run). Instead: wait for
      // the resolve to provably be in flight (the race is armed), then advance
      // in a loop — each pass either fires the now-scheduled timeout or hands
      // the executor another slice; a regression that never schedules the
      // timeout spins until the suite's `.timeLimit` fails it loudly.
      var enteredCalls = entered.makeAsyncIterator()
      await enteredCalls.next()
      while model.state.isLoading { await clock.advance(by: .seconds(8)) }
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
      resolveLiveDatabase: { database },
      installLive: { _ in },
      installFallback: { fallbackRuns.withValue { $0 += 1 } }
    )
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
    // Deterministic gating, mirroring the rescheduling coalescing test: the
    // first resolve announces itself on `entered`, then parks on `gate` until
    // the test has finished asserting — no real-time sleeps, no timing
    // guesses, and the parked resolve is released (not abandoned) so nothing
    // leaks into suite teardown.
    let (entered, enteredContinuation) = AsyncStream<Void>.makeStream()
    let (gate, gateContinuation) = AsyncStream<Void>.makeStream()

    let bootstrap = AppBootstrap(
      resolveLiveDatabase: {
        resolveCallCount.withValue { $0 += 1 }
        enteredContinuation.yield(())
        for await _ in gate { break }
        return database
      },
      installLive: { _ in },
      installFallback: {}
    )
    let model = AppBootstrapModel(bootstrap: bootstrap, timeout: .seconds(8))

    let firstStart = Task { await model.start() }
    var enteredCalls = entered.makeAsyncIterator()
    // The first resolve is provably in flight (parked on `gate`), so the
    // model is provably still `.loading` when the second call arrives.
    await enteredCalls.next()

    // A reentrancy-safe `start()` makes this an instant no-op via the
    // has-started guard; the old settled-state-only guard would let it
    // through (state is still `.loading` until the resolve *completes*),
    // doubling the resolve count.
    await model.start()
    #expect(resolveCallCount.value == 1)
    #expect(model.state.isLoading)

    // Release the parked resolve and drain the first call to completion.
    gateContinuation.yield(())
    gateContinuation.finish()
    await firstStart.value
  }
}

extension AppBootstrapModel.State {
  fileprivate var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}
