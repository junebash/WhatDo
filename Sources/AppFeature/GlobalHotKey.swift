// GlobalHotKey.swift
//
// DO-30 (PRD §8.7, roadmap P6 #1): the system-wide quick-capture shortcut.
// Wraps the Carbon Event Manager's RegisterEventHotKey / InstallEventHandler —
// the one hotkey mechanism that fires while WhatDo is not frontmost *and* needs
// no Accessibility/Input-Monitoring permission, so it works inside the App
// Sandbox (App/Resources/WhatDo.entitlements) with zero onboarding friction.
// NSEvent.addGlobalMonitorForEvents was the other candidate; it only delivers
// keyboard events once the app is Accessibility-trusted, which this app has no
// other reason to ask for. See DO-30 design §2.
//
// Everything here is `internal`: nothing outside AppFeature calls Carbon
// directly, and AppModel.startGlobalHotKey() is the only surface this file adds
// to AppModel. Nothing here is a @Dependency — there is no OS registration
// worth mocking (round-brief instruction); `swift test` never constructs a
// GlobalHotKeyCenter, and the summon path (presentCapture) is already tested.
// The OS half is verified by the manual matrix in the DO-30 design, §8.
//
// DO-16: the whole file is macOS-only — Carbon's HIToolbox and the global
// hotkey concept it implements don't exist on iOS (there is no "not
// frontmost" for an iOS app to receive a system-wide chord in). The iOS app
// has no equivalent yet (DO-14 gives it an on-screen capture button instead);
// `AppModel.hotKeyCenter` in `AppFeature.swift` carries the matching
// `#if os(macOS)` guard so the type this file defines is never referenced
// from a target building for iOS.
#if os(macOS)

  import AppKit
  import Carbon.HIToolbox

  /// One system-wide key chord, in Carbon's own vocabulary (virtual key code +
  /// modifier mask) — no translation layer between here and `RegisterEventHotKey`.
  struct GlobalHotKey: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// WhatDo's fixed default: ⌥Space. This is a deliberate, one-constant
    /// override of the brief's suggested ⌃⌥Space — see DO-30 design §3. In
    /// short: ⌃⌥Space is macOS's own default "Select next input source" binding
    /// and would fail *silently* for multi-input-source users (registers noErr,
    /// OS eats the chord); ⌥Space instead fails *loudly* at registration if ever
    /// rejected, and is Alfred's/Raycast's shipped default. No remap UI exists or
    /// is planned through roadmap P19; if one is ever added, widening
    /// `startGlobalHotKey()` to take a `GlobalHotKey` argument is additive.
    static let `default` = GlobalHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
  }

  /// Owns exactly one live Carbon hotkey registration for the process's lifetime.
  /// `AppModel` constructs exactly one instance (see `AppModel.startGlobalHotKey()`).
  ///
  /// Single-instance / single-hotkey by design: the roadmap has exactly one
  /// global-shortcut consumer through P19, so this does NOT build an
  /// `EventHotKeyID`-keyed dispatch table. The Carbon callback reaches the one
  /// live instance through the `active` back-pointer below rather than reading
  /// back `EventHotKeyID` via `GetEventParameter`. Correctness note for future
  /// maintainers: **do not construct a second `GlobalHotKeyCenter` in this
  /// process** — `InstallEventHandler` is not scoped to one hotkey ID, so both
  /// would receive every hotkey-pressed event, and `active` only ever points at
  /// the most recently constructed instance. If a second global shortcut is ever
  /// needed, migrate to a `userData`/`GetEventParameter` dispatch keyed by
  /// `EventHotKeyID.id` (pass `Unmanaged.passUnretained(self)` as the
  /// `InstallEventHandler` userData and read it back in the trampoline).
  ///
  /// `@MainActor` because its only caller (`AppModel`) is main-actor-isolated and
  /// Carbon dispatches the callback on the main run loop.
  @MainActor final class GlobalHotKeyCenter {
    /// The Carbon `@convention(c)` trampoline (see `globalHotKeyTrampoline`) is a
    /// bare function pointer with no capture list; it reaches the live instance
    /// through this weak back-pointer. `weak` (not `unowned`) so a torn-down
    /// instance simply stops firing rather than crashing a stray in-flight event.
    fileprivate static weak var active: GlobalHotKeyCenter?

    // `nonisolated(unsafe)`: `deinit` on a `@MainActor` class runs nonisolated
    // (no `isolated deinit` in this toolchain), so it can't touch actor-isolated
    // storage under strict concurrency checking without this. Genuinely safe —
    // by the time `deinit` runs there are no other references to `self`, so no
    // concurrent access to these `OpaquePointer`-backed refs is possible.
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    fileprivate var handler: (() -> Void)?

    init() {}

    deinit {
      // Safe from a nonisolated deinit on a @MainActor type: no concurrent access
      // to this instance's storage is possible once deinit runs.
      if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
      if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
    }

    /// Register `hotKey` and invoke `handler` on the main actor each time it
    /// fires. Replaces any prior registration this instance held (so a re-call
    /// never leaks refs). Logs — never throws or surfaces to the UI — if the OS
    /// refuses (another app/system binding already owns the chord); see §5 doc
    /// and DO-30 design §3's failure-mode discussion. The status code is logged
    /// so a `-9868` (Sequoia Option/Shift-only rejection, DO-30 design §3) is
    /// diagnosable at hand-verify.
    ///
    /// `InstallEventHandler`'s status is checked symmetrically with
    /// `RegisterEventHotKey`'s, and a failure here bails out before registering
    /// the chord at all: an OS-level hotkey with no handler wired behind it would
    /// fire on the OS side, invoke nothing, and log nothing — a silently dead
    /// hotkey, exactly the invisible failure mode ⌥Space was chosen to avoid
    /// (§3 "fail loud, never silent").
    func register(_ hotKey: GlobalHotKey, handler: @escaping () -> Void) {
      unregister()
      self.handler = handler
      Self.active = self

      // One `kEventHotKeyPressed` spec only: capture is a discrete press→summon
      // gesture, not press-and-hold, so the release event has nothing to do.
      var eventType = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard),
        eventKind: UInt32(kEventHotKeyPressed)
      )
      let handlerStatus = InstallEventHandler(
        GetEventDispatcherTarget(),
        globalHotKeyTrampoline,
        1,
        &eventType,
        nil,
        &eventHandlerRef
      )
      if handlerStatus != noErr {
        NSLog("DO-30 GlobalHotKeyCenter: InstallEventHandler failed, status \(handlerStatus)")
        return
      }

      let hotKeyID = EventHotKeyID(signature: fourCharCode("WHDO"), id: 1)
      let status = RegisterEventHotKey(
        hotKey.keyCode,
        hotKey.modifiers,
        hotKeyID,
        GetEventDispatcherTarget(),
        0,
        &hotKeyRef
      )
      if status != noErr {
        // PRD §8.10's "never silent" governs sync/mutation rejects the user acted
        // on — not a hotkey the OS declined to grant, for which WhatDo has no
        // banner slot and no in-app remedy (no remap UI). ⌘N and the on-screen
        // Capture button remain fully functional, so capture itself never
        // silently fails. Logged (not printed) so it's discoverable in Console.
        NSLog("DO-30 GlobalHotKeyCenter: RegisterEventHotKey failed, status \(status)")
      }
    }

    /// Tear down this instance's registration, if any. Called by `register` (so a
    /// re-register never leaks) and available for explicit teardown.
    func unregister() {
      if let hotKeyRef {
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
      }
      if let eventHandlerRef {
        RemoveEventHandler(eventHandlerRef)
        self.eventHandlerRef = nil
      }
      handler = nil
    }
  }

  /// The Carbon trampoline `InstallEventHandler` invokes on each
  /// `kEventHotKeyPressed`. A **named top-level function**, not a closure literal:
  /// `EventHandlerUPP` is a bare `@convention(c)` pointer with no captured
  /// context, and a named function is the least version-fragile way to satisfy
  /// that — the pattern `soffes/HotKey` uses for this exact API.
  private func globalHotKeyTrampoline(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
  ) -> OSStatus {
    // Carbon delivers this on the main run loop (the thread AppKit/SwiftUI events
    // arrive on) — every reference implementation of this API relies on that. The
    // assertion makes the assumption explicit rather than unstated. If it ever
    // fails to compile against the SDK's interop surface, the assumption-free
    // fallback is `DispatchQueue.main.async { @MainActor in ... }`.
    MainActor.assumeIsolated { GlobalHotKeyCenter.active?.handler?() }
    return noErr
  }

  /// Packs up to 4 ASCII characters into the `FourCharCode` Carbon wants for an
  /// `EventHotKeyID.signature` — WhatDo's app-specific tag so the OS can tell its
  /// hotkey apart from any other app's.
  private func fourCharCode(_ string: StaticString) -> FourCharCode {
    var result: FourCharCode = 0
    for byte in UnsafeBufferPointer(
      start: string.utf8Start,
      count: min(string.utf8CodeUnitCount, 4)
    ) { result = (result << 8) + FourCharCode(byte) }
    return result
  }

  // MARK: - AppModel wiring (kept here so AppFeature.swift stays AppKit-free)

  extension AppModel {
    /// Register DO-30's system-wide capture shortcut (⌥Space; PRD §8.7, roadmap
    /// P6 #1) so it fires even while WhatDo isn't frontmost. **Call exactly once,
    /// and only from `WhatDoApp.init()`** — the live app's true entry point,
    /// immediately after constructing this `AppModel`. Never from `AppModel.init()`,
    /// a `View.task`, or any test/preview: `AppFeatureTests` and the `#Preview`
    /// construct `AppModel()` directly and repeatedly, and swift-testing runs in
    /// parallel — auto-registering would put a real, process-wide Carbon hotkey on
    /// the developer's/CI machine every run. That structural unreachability is the
    /// safety mechanism (per the brief: don't add a DI seam to test the OS half);
    /// the `guard` below only makes a second *intentional* call idempotent,
    /// matching `presentCapture()`'s own re-entry style.
    public func startGlobalHotKey() {
      guard hotKeyCenter == nil else { return }
      let center = GlobalHotKeyCenter()
      center.register(.default) { [weak self] in self?.summonCapture() }
      hotKeyCenter = center
    }

    /// What DO-30's global shortcut triggers: bring WhatDo frontmost, raise a
    /// window, then open capture. Split out as a named model-level behavior
    /// (rather than inlined at the register call site) so the activate-then-
    /// present composition is legible; in-window callers (⌘N, toolbar/sidebar
    /// buttons) call `presentCapture()` directly and never need to re-activate.
    ///
    /// Uses the deprecated `activate(ignoringOtherApps: true)` on purpose, not the
    /// macOS-14+ parameterless cooperative `activate()`: the cooperative model is
    /// "a request the system may deny" — and the *only* situation this method runs
    /// in is "another app is currently frontmost," which is exactly where the
    /// cooperative call can be declined. A deprecation warning is a cheaper price
    /// than a "global" shortcut that no-ops from the background. Re-check if Apple
    /// hard-removes `ignoringOtherApps:` in a future SDK (documented so it isn't
    /// "fixed" back without re-reading why).
    ///
    /// `activate` alone doesn't guarantee an existing but non-key window
    /// (minimized / behind others) comes forward, so raise one explicitly.
    public func summonCapture() {
      NSApp.activate(ignoringOtherApps: true)
      (NSApp.windows.first(where: \.isVisible) ?? NSApp.windows.first)?.makeKeyAndOrderFront(nil)
      presentCapture()
    }
  }

#endif
