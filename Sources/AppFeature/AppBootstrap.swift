// AppBootstrap
//
// DO-117: decouple showing the window from opening the database.
//
// The bug this fixes: `WhatDoApp.init` used to run a synchronous, unbounded
// open+migrate of the App-Group SQLite store on the main thread *before* the
// window existed, wrapped in `try?`. On a first launch the OS parks that main
// thread in the App-Group/TCC container-provisioning syscall (`guarded_open_np`)
// until the user approves a permission pane — and `try?` catches throws, not
// stalls — so the app launched windowless and silently hung.
//
// The fix is a small bootstrap state machine the root view switches over:
//
//   loading ──▶ ready(AppModel)      the live on-disk store resolved in time
//           └─▶ degraded(AppModel)   it didn't; an in-memory fallback is used
//
// The window is shown immediately (`.loading` renders an inert spinner that
// touches no database), the open+migrate runs OFF the main thread under a
// timeout, and `AppModel` — whose `@FetchAll`/`@Dependency` graph binds to
// `defaultDatabase` at construction — is built only *after* the resolved store
// is installed. That ordering is the load-bearing invariant: nothing that reads
// `\.defaultDatabase` may exist before the resolved store is installed.

import DatabaseClient
import Dependencies
import SQLiteData
import SwiftUI

// MARK: - Bootstrap seams

/// The three side-effecting steps app launch is decoupled into (DO-117), packaged
/// as overridable closures so ``AppBootstrapModel``'s state transitions can be
/// unit-tested against an injected open that succeeds, throws, or hangs — without
/// ever touching a real App-Group container (a system API, not stubbing territory).
///
/// The live wiring is ``liveApp``; tests supply their own.
public struct AppBootstrap: Sendable {
  /// Open + migrate the live on-disk App-Group store, returning the writer
  /// **without** installing it into global dependency state. This is the step
  /// that can stall on first-launch container provisioning, so it is run off the
  /// main thread and raced against a timeout.
  public var resolveLiveDatabase: @Sendable () async throws -> any DatabaseWriter

  /// Install a resolved database as the live app stack (`defaultDatabase` + a
  /// live `ApiClient`), via `prepareDependencies`. Runs on the main actor,
  /// immediately before ``AppModel`` is constructed against it.
  public var installLive: @Sendable (any DatabaseWriter) -> Void

  /// Install the degraded in-memory fallback stack (an ephemeral throwaway store
  /// + an offline `ApiClient`), via `prepareDependencies`. Used when the live
  /// store can't be opened within the timeout.
  public var installFallback: @Sendable () -> Void

  public init(
    resolveLiveDatabase: @escaping @Sendable () async throws -> any DatabaseWriter,
    installLive: @escaping @Sendable (any DatabaseWriter) -> Void,
    installFallback: @escaping @Sendable () -> Void
  ) {
    self.resolveLiveDatabase = resolveLiveDatabase
    self.installLive = installLive
    self.installFallback = installFallback
  }
}

extension AppBootstrap {
  /// The real app wiring: resolve the App-Group store off-main
  /// (``DatabaseClient/WhatDoDatabase/openAppGroupStore()``), and install either
  /// the live stack or the in-memory fallback through `prepareDependencies` — the
  /// one place per app lifetime `defaultDatabase`/`apiClient` are prepared, and
  /// only ever after the (inert) window is already on screen.
  public static let liveApp = AppBootstrap(
    resolveLiveDatabase: { try WhatDoDatabase.openAppGroupStore() },
    installLive: { database in prepareDependencies { $0.installLiveApp(database: database) } },
    installFallback: { prepareDependencies { $0.installInMemoryFallback() } }
  )
}

// MARK: - Bootstrap state machine

/// The launch state machine (DO-117): drives `loading → ready / degraded`,
/// running the potentially-stalling database open off the main thread under a
/// timeout and constructing ``AppModel`` only once the store resolves.
///
/// Held by each platform shell as the window's `@State`; the window renders
/// immediately and its `.task` calls ``start()``. Scene-level chrome that needs
/// the model before it exists (the macOS ⌘N command, the `Settings` scene) reads
/// ``appModel`` and disables/placeholders itself while it is `nil`.
@MainActor @Observable public final class AppBootstrapModel {
  public enum State {
    /// The window is up showing an inert spinner while the store opens. Nothing
    /// here may read `\.defaultDatabase` — it isn't installed yet.
    case loading
    /// The live on-disk store resolved and is installed; the model is bound to it.
    case ready(AppModel)
    /// The store didn't resolve in time; the model is bound to a throwaway
    /// in-memory store and carries ``AppModel/persistenceWarning``.
    case degraded(AppModel)
  }

  public private(set) var state: State = .loading

  /// The resolved model, or `nil` while still ``State/loading`` — for scene-level
  /// chrome that must render before launch settles.
  public var appModel: AppModel? {
    switch state {
    case .loading: return nil
    case .ready(let model), .degraded(let model): return model
    }
  }

  @ObservationIgnored private let bootstrap: AppBootstrap
  @ObservationIgnored private let timeout: Duration
  @ObservationIgnored private let onReady: @MainActor (AppModel) -> Void

  /// Guards ``start()`` against reentrancy. A settled-state check alone
  /// (`state == .loading`) isn't enough: `state` doesn't change until the
  /// resolve/install work completes, so a second call arriving *while the
  /// first is still in flight* would see `.loading` too and launch its own
  /// independent resolve + install racing the first's. This flag is set
  /// synchronously, before the first `await` in ``start()``, and
  /// `AppBootstrapModel` is `@MainActor`, so the read-then-set is atomic: a
  /// second concurrent ``start()`` call — e.g. macOS closing and reopening
  /// the window mid-stall re-runs the root view's `.task` while the first
  /// call is still parked inside ``resolveRacingTimeout(_:timeout:)`` — sees
  /// this already `true` and returns immediately. Never reset, including on
  /// the failure branch: this app's launch is deliberately start-once, no
  /// mid-session hot-swap back to the live store (see ``timeout``'s doc).
  @ObservationIgnored private var hasStarted = false

  /// - Parameters:
  ///   - bootstrap: The launch seams; defaults to the real ``AppBootstrap/liveApp``.
  ///   - timeout: How long to wait for the on-disk store before dropping to the
  ///     in-memory fallback. Deliberately generous: the visible spinner already
  ///     cures the *silent* windowless hang this ticket is about, so the
  ///     auto-fallback is only a secondary net for a genuinely-stuck open — a
  ///     short timeout risks the worse outcome of stranding a user in the
  ///     throwaway store while a transient provisioning stall was about to
  ///     resolve into the *real* one (which we deliberately don't hot-swap back
  ///     in mid-session). If the stall is ever confirmed to be a human-facing
  ///     approval pane rather than a sub-second provisioning blip, prefer a
  ///     manual "continue in temporary mode" affordance over any automatic
  ///     downgrade — see the ticket.
  ///   - onReady: Run once with the constructed model, for both the ready and
  ///     degraded outcomes — the shells' start-of-life side effects
  ///     (`startGlobalHotKey()`, `startNotificationScheduling()`) that used to
  ///     live in `App.init` but must now wait until the model exists. The shells
  ///     gate data-touching effects on ``AppModel/persistenceWarning`` so the
  ///     degraded throwaway store never drives them (e.g. notification reconcile).
  public init(
    bootstrap: AppBootstrap = .liveApp,
    timeout: Duration = .seconds(15),
    onReady: @escaping @MainActor (AppModel) -> Void = { _ in }
  ) {
    self.bootstrap = bootstrap
    self.timeout = timeout
    self.onReady = onReady
  }

  /// Resolve the store (off-main, under the timeout), install the resulting
  /// stack, build the model against it, and settle into ``State/ready`` or
  /// ``State/degraded``. Idempotent — a second call once launch has settled is a
  /// no-op — so the root view's `.task` can call it unconditionally.
  public func start() async {
    guard !hasStarted else { return }
    hasStarted = true
    switch await Self.resolveRacingTimeout(bootstrap.resolveLiveDatabase, timeout: timeout) {
    case .success(let database):
      bootstrap.installLive(database)
      let model = AppModel()
      onReady(model)
      state = .ready(model)
    case .failure:
      bootstrap.installFallback()
      let model = AppModel(persistenceWarning: Self.degradedWarning)
      onReady(model)
      state = .degraded(model)
    }
  }

  /// The persistent, plain-spoken banner text for the degraded fallback — it says
  /// what actually happened and what the user can do (PRD §8.10 honesty).
  public static let degradedWarning =
    "Couldn't open your saved data. WhatDo is running in temporary mode — changes you make "
    + "now won't be saved. Quit and reopen WhatDo to try again."

  /// Runs `operation` off the main actor, racing it against `timeout`.
  ///
  /// If the timeout wins, the operation's task is **abandoned**, not just
  /// cancelled: a stalled `open()` syscall is uncancellable, so the parked
  /// (background) thread simply leaks until the syscall eventually returns, at
  /// which point its result is dropped. That is safe precisely because
  /// `resolveLiveDatabase` returns a writer without installing it — a late,
  /// no-longer-wanted live database never overwrites the fallback mid-session,
  /// which would be far more dangerous than making the user relaunch.
  ///
  /// A structured task group is deliberately avoided: it awaits all children at
  /// scope exit, so the parked child would hang this function forever even after
  /// the timeout fired.
  private static func resolveRacingTimeout(
    _ operation: @escaping @Sendable () async throws -> any DatabaseWriter,
    timeout: Duration
  ) async -> Result<any DatabaseWriter, any Error> {
    @Dependency(\.continuousClock) var clock

    let race = LockIsolated(Race())
    return await withCheckedContinuation {
      (continuation: CheckedContinuation<Result<any DatabaseWriter, any Error>, Never>) in
      @Sendable func settle(_ result: Result<any DatabaseWriter, any Error>) {
        let won = race.withValue { state -> Bool in
          guard !state.settled else { return false }
          state.settled = true
          return true
        }
        guard won else { return }
        race.withValue {
          $0.timeoutTask?.cancel()
          $0.workTask?.cancel()
        }
        continuation.resume(returning: result)
      }

      // Detached so the (possibly stalling) open runs OFF the caller's main
      // actor — parking a background pool thread, never the UI thread.
      let workTask = Task.detached {
        do { settle(.success(try await operation())) } catch { settle(.failure(error)) }
      }
      let timeoutTask = Task {
        do {
          try await clock.sleep(for: timeout)
          settle(.failure(TimedOut()))
        } catch {
          // Cancelled once the other side won — nothing to do.
        }
      }
      race.withValue {
        $0.workTask = workTask
        $0.timeoutTask = timeoutTask
        // If a side already won before these were stored (an instant resolve),
        // cancel the loser now so it doesn't linger.
        if $0.settled {
          workTask.cancel()
          timeoutTask.cancel()
        }
      }
    }
  }

  private struct Race {
    var settled = false
    var workTask: Task<Void, Never>?
    var timeoutTask: Task<Void, Never>?
  }

  private struct TimedOut: Error {}
}

// MARK: - Root view

/// The app's true root, above both platform shells (DO-117): it renders the
/// window's content immediately as an inert loading state, kicks off
/// ``AppBootstrapModel/start()``, and swaps in the real `content` — the macOS
/// ``AppView`` or the iOS `AppTabView` — only once the model is built against a
/// resolved store. The degraded outcome renders the identical `content`; its
/// in-memory nature is surfaced by ``AppModel/persistenceWarning`` through the
/// shell's existing banner.
public struct AppRootView<Content: View>: View {
  private let model: AppBootstrapModel
  @ViewBuilder private let content: (AppModel) -> Content

  public init(model: AppBootstrapModel, @ViewBuilder content: @escaping (AppModel) -> Content) {
    self.model = model
    self.content = content
  }

  public var body: some View {
    Group {
      switch model.state {
      case .loading: AppBootstrapLoadingView()
      case .ready(let appModel), .degraded(let appModel): content(appModel)
      }
    }.task { await model.start() }
  }
}

/// The inert waiting state shown while the store opens. Deliberately touches no
/// database or client — it must be safe to render before `\.defaultDatabase` is
/// installed (see ``AppBootstrapModel/State/loading``).
struct AppBootstrapLoadingView: View {
  var body: some View {
    VStack(spacing: 12) {
      ProgressView()
      Text("Opening your data…").foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).padding()
  }
}
