# DO-100 — iOS extension spike: write-while-locked / low-memory

**Status:** Decided (2026-07-21). Code landed as part of DO-100/DO-13.
**Question (roadmap P15, pulled forward as prereq for DO-12):** can a Share
Extension write to the App-Group SQLite store while the device is locked
(iOS data-protection), and survive the extension memory ceiling / jetsam,
without corrupting the store?

## Why this is a documentation+config spike, not a device experiment

Two things rule out an empirical, "run it and see" spike at this point in the
sequence:

1. **The iOS Simulator cannot enforce data protection or jetsam.** Simulator
   file access ignores `NSFileProtectionType` entirely (files stay readable
   regardless of the simulated "lock" state), and there is no reliable way to
   force a simulator process past a memory ceiling the way a real device's
   jetsam does. Any pass/fail signal from the simulator on these two questions
   would be fake confidence.
2. **No extension target exists yet.** The Share Extension itself is DO-12,
   explicitly out of scope for this ticket group (p14-ios-store: DO-100 →
   DO-13 → DO-16). DO-100 is scoped as the prereq that settles *policy and
   plumbing* before DO-12 writes the extension.

So this spike's deliverable is: derive the correct behavior from documented
iOS Data Protection semantics, implement it in the shared store bootstrap
(`WhatDoDatabase`), and leave a real on-device empirical check as a follow-up
gate — the same category as DO-11's live acceptance walk.

## Findings

### 1. Data protection class

iOS's default file protection class for an app that carries the Data
Protection entitlement (implicit whenever the app is sandboxed with no
`NSFileProtectionKey` override) is
**`NSFileProtectionCompleteUntilFirstUserAuthentication`**, not `.complete`.
Under that class, a file is decryptable any time after the *first* unlock
following a boot — including while the device is subsequently locked again.
That is exactly the scenario a Share Extension needs: it launches from the
share sheet, which requires the device to be unlocked to reach in the first
place for the ordinary case, but iOS can also invoke extensions from
background contexts while the screen is off. `.completeUntilFirstUserAuthentication`
covers every case except one: a write attempted before *any* unlock since a
fresh reboot. That gap is accepted, not solved — it is the same gap every
iOS app with a Data Protection entitlement lives with (Mail, Messages, etc.
all behave the same way), and it is vanishingly rare in practice (a phone
sits unopened from boot). `.complete` (locked out entirely whenever the
screen is off) is not viable for this store: the whole point is that the
extension writes while the *main app* may not be running and the device may
be locked at write time.

### 2. The WAL/SHM sidecar gotcha (the actual discriminator)

GRDB's `DatabasePool` — what `WhatDoDatabase` already opens the store
with — forces WAL journal mode, which creates `<db>-wal` and `<db>-shm`
sidecar files alongside the main database file. **These sidecars are
independently-created files; they do not inherit an explicitly-set
protection class from the main db file.** Setting `.protectionKey` on the
`.db` file alone leaves `-wal`/`-shm` at whatever the ambient default is —
which is a live risk *even though* the ambient default already happens to be
`.completeUntilFirstUserAuthentication` here, because that equivalence is
incidental (it would silently break if this app ever set a different default
via `NSFileProtectionKey`, or if a future migration briefly used a stronger
class). The fix is explicit: set the same protection class on all three
paths (db, `-wal`, `-shm`) every time the App-Group store is bootstrapped.
See `WhatDoDatabase.protectAppGroupStore(at:)`.

### 3. Memory ceiling / jetsam

A Share Extension's only interaction with this store is a single
`DatabaseClient.enqueue(_:)` call for the one captured mutation. Traced
through `DatabaseClient.swift`: `enqueue` runs a bounded transaction —
targeted `WHERE`-scoped reads/writes plus, for the rare mutation that can
close a `blocks` cycle, one bounded fetch of the live `BlocksLinkRecord`
table. It never calls `rebuildFromServerLog` (that path is sync/rollback-only
and lives entirely in the main app — `AppModel`/`SyncEngine`, never reachable
from a capture-only extension). So the extension's peak memory usage does not
scale with store size or mutation-log length; it stays small and bounded by
construction, independent of whatever the extension's actual jetsam ceiling
is on a given iOS version/device. No code change was needed for this
finding — it's a property the existing `enqueue` design already has,
recorded here as the DO-100 answer.

### 4. Kill-mid-write safety

If the extension is jetsam-killed mid-transaction, SQLite's WAL durability
guarantees the transaction is either fully committed or entirely absent —
never torn. The next opener (the main app, or the extension again next time)
recovers cleanly with no corruption and no manual recovery step. This is a
general SQLite/WAL property, not something this spike had to prove fresh.

### 5. Concurrency

DO-91's multi-writer spike (`Sources/multiwriterspike`) already proved that
two OS processes can concurrently append to this exact store, opened via
this exact `DatabaseClient.enqueue` path, without corruption or lock
failures — under `WhatDoDatabase.defaultConfiguration`'s `busyMode =
.timeout(5)` hardening. A future Share Extension process opens the *same*
store through the *same* configuration (it is not a separate bootstrap
path), so DO-91's finding already covers "app + extension write at the same
time"; this spike did not need to re-run it.

## Decision

**Proceed.** No blocking issue. Land:

- `WhatDoDatabase.protectAppGroupStore(at:)` (`Sources/DatabaseClient/Schema.swift`,
  `#if os(iOS)`-gated — file protection classes are an iOS-only concept;
  macOS has no equivalent API and needs none, since macOS's per-file Data
  Protection story is FileVault at the volume level, not per-file classes).
  Sets `.completeUntilFirstUserAuthentication` on the db file and both WAL
  sidecars, skipping any path that doesn't exist yet (defensive — a fresh
  store may not have created `-wal`/`-shm` yet on the very first call within
  the same process, though in practice `DatabasePool` opening in WAL mode
  creates them immediately).
- Wired into `bootstrapLiveApp` (`Sources/AppFeature/AppFeature.swift`) right
  after the App-Group `bootstrapDatabase` call — the single choke point every
  process that opens this store (today: the macOS app; tomorrow: the iOS app
  and, eventually, the Share Extension) passes through, so the protection
  policy lands correctly regardless of which process is first to create the
  store.

## Residual risk / human-only gate

**On-device confirmation is still owed**, once DO-12 actually builds the
Share Extension: verify on a real, passcode-locked iPhone that a share-sheet
capture while locked actually reaches the store and is visible on next Mac
sync. That is a device+human gate in the same category as DO-11's live
acceptance walk — flagged here rather than silently assumed. The simulator
smoke test added under DO-16 (store opens and one write succeeds inside an
iOS process) proves the plumbing compiles and runs on iOS; it does not and
cannot prove the lock-state semantics above.

**DO-16 simulator smoke test, done:** `WhatDo-iOS` built and ran on an iOS 26
simulator (`iPhone 17`) via `tuist build`/`tuist run` and XcodeBuildMCP.
`bootstrapLiveApp()` — including the `#if os(iOS)` `protectAppGroupStore(at:)`
call this doc specifies — ran without throwing: the app reached a live,
seeded UI (Views list, Areas & Projects empty state) rather than falling
back to the in-memory stack `try?` would silently leave it on, and a
non-blocking "Sync failed" banner appeared exactly as designed (no server was
running for this smoke test). Confirmed the resolved store path is the
simulator's own isolated App-Group container
(`~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Containers/Shared/AppGroup/...`),
never the Mac's real `~/Library/Group Containers/group.com.junebash.WhatDo/`
(its `SQLiteData.db` mtime was unchanged before/after this session). See the
DO-16 commit for build/run detail.
