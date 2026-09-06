# Native → PWA parity checkpoint

2026-09-06. This is a validated implementation checkpoint, not a declaration that every native edge case has been audited. Continue the audit before retiring native clients. No Swift server source was changed.

## Architecture and running

React/Vite TypeScript frontend uses the existing Swift/Hummingbird `/sync/push` and `/sync/pull` protocol through a same-origin `/api` proxy. `packages/core/src/workspace.ts` owns validated wire shapes for all nine entity kinds and the ordered/optimistic fold. `behavior.ts` owns domain invariants, urgency, filtering, review and reminders. The original Phase 1 API and Swift-generated action fixture remain intact.

`apps/web/src/store.ts` uses one atomic IndexedDB snapshot containing the sequenced log, optimistic outbox, projection, cursor and rejected edits. Accepted mutations remain optimistic until pulled; a push cursor never skips unseen remote mutations. BroadcastChannel updates other tabs; Web Locks serialize sync. This deliberately replays the log rather than adding a database abstraction; split indexed tables when replay becomes measurably slow. Server rejections remain recoverable instead of silently dropping user edits.

`main.tsx` owns hash navigation and the six primary screens; `Inspector.tsx`, `ViewEditor.tsx`, `Settings.tsx`, and `ui.tsx` own editing and reusable browser interactions. Native selects, date inputs and modal dialogs replace platform-specific controls. The narrow layout uses a full-screen inspector; desktop keeps context beside it. Local preferences are distinct from synced workspace data.

Use `amp orb services ensure` for Swift/Postgres and Vite. The Swift service writes its assigned port to ignored `.amp/runtime/swift-port`, which Vite reads. Outside an orb, set `API_BASE_URL` or use the default Swift port 8080. For production smoke tests, build then use a managed Vite preview service. Deployment must serve root-scoped assets and proxy `/api` to Swift; Vite preview is not a production deployment plan.

## Traceable inventory

Status: **I** implemented; **A** intentionally adapted; **R** needs further parity/verification review; **B** genuine platform gap. Paths under `Sources/` and `Tests/` are retained audit anchors, not claims that every test has been translated.

| Native source / test anchor | User-facing scope | Web owner | Status / evidence |
| --- | --- | --- | --- |
| AppFeature / AppFeatureTests | Engage, Inbox, Planning, Review, Tags, Settings; selection | main.tsx | I/A: hash routes, keyboard capture, responsive navigation; browser workflow |
| CaptureFeature / CaptureFeatureTests | Quick capture, inbox creation | main.tsx Capture; manifest share target | I/A: modal and GET title/text/url sharing; capture exercised desktop/mobile/offline; OS share integration R |
| InboxFeature / InboxFeatureTests; ContainerPickerFeature | Clarify oldest, assign/create parent, to-do/backlog, convert | main.tsx; Inspector.tsx | I: parent validation and clarify browser test; full sequential clarify edge coverage R |
| ListFeature / ListFeatureTests | Available ranked work, complete, details | main.tsx; behavior.ts | I: completion browser test, availability unit tests |
| PlanningFeature / PlanningFeatureTests | Nested areas/projects, statuses, terminal work, hierarchy | main.tsx; Inspector.tsx | I/A: expandable tree and explicit parent selection instead of drag gestures; descendant resolution/cycle tests |
| ReviewFeature / ReviewFeatureTests | Due reviews, checklists, skip, mark reviewed, cadence | main.tsx; Inspector.tsx; workspace.ts | I: guided browser review; cadence seeds now, clear removes date, calendar month clamp unit tests |
| SharedModels / SharedModelsTests | Titles, parent, status, priority, effort, energy, dates | workspace.ts; Inspector.tsx | I: validated all-kind protocol, live field round trip; preserves untouched field precision |
| SharedMutations / SharedMutationsTests | Delete, terminal transitions, same-ID conversion, links | behavior.ts; Inspector.tsx | I/R: cycles/cascades/conversion unit tests; conversion relationship semantics require decision below |
| UrgencyEngine / UrgencyEngineTests | Eight-term urgency, explanatory ledger | behavior.ts; Inspector.tsx | I: all terms, ancestor/tag influence, blocking, UTC planned-day tests; ledger browser assertion |
| ViewSpec / ViewSpecTests | AND/OR filters, sort, grouping, limits, inclusion | behavior.ts; ViewEditor.tsx | I/A: native evaluator semantics with functional web editor; unknown conditions preserved; unit tests |
| SeedDefaults / SeedDefaultsTests | Native presets and energy defaults | store.ts | I: stable seed IDs and persistence tests |
| AppFeature; SharedModels | Tags, membership, energy CRUD/reorder; coefficients | Settings.tsx; Inspector.tsx | I: tag browser test; membership/energy cleanup unit test; expanded CRUD browser coverage R |
| NotificationScheduling / NotificationSchedulingTests | Per-kind due/planned/defer reminder toggles, local 9am | Settings.tsx; main.tsx; behavior.ts | A/B: open-app notifications and historical-boundary suppression tested; reliable closed-app scheduled delivery needs push/scheduling backend or platform integration |
| SharedAPI, ApiClient, SyncEngine / corresponding Tests | Persistence, sync, ordered mutations, offline/retry | workspace.ts; store.ts | I: Swift fixture, live all-nine-kind round trip/idempotency/rejection, atomicity/concurrent writes, offline reload/write and second-device browser test |
| Existing web Phase 1; pivot/readiness docs | Browser app shell and installability | public/*; pwa.ts; vite.config.ts | I/A: manifest/icons, versioned precache, API excluded, update notice without forced reload; offline cache tested; actual iOS/Android install R |
| Native design surfaces | Loading, empty, error, rejection, narrow layouts | main.tsx; style.css; ui.tsx | I/R: empty/error surfaces implemented; mobile no-overflow and rejection recovery browser test; representative screenshots inspected, exhaustive state/keyboard audit still R |

Audit context: `docs/linux-first-web-electron-pivot.md`, `README.md`, `PROJECT-READINESS.md`, native model/mutation/urgency/ViewSpec and feature tests. Native global search, undo, onboarding, multiselect and action recurrence were not found as implemented native features. Do not invent them as migration blockers without contrary source evidence. No speculative Electron implementation was added.

## Verification at checkpoint

- `npm --prefix typescript run check`: passed Prettier, TypeScript, no-unused lint checks, 25 core tests + 7 store tests (live test skipped by default), production build. Bundle: 345.16 kB JS / 105.16 kB gzip. Rollup emits harmless annotation warnings from Zod.
- `WHATDO_INTEGRATION_SERVER=http://127.0.0.1:31975 npm --prefix typescript test`: **26 core + 7 store passed**, using actual Swift/Hummingbird and Postgres. Live test exercises all entity kinds, field families, duplicate push, missing-parent rejection and conversion. Only test-created entities are tombstoned; append-only test history remains.
- From `typescript/`: `WHATDO_WEB_URL=http://127.0.0.1:31420 CHROME_PATH=/home/user/.agent-browser/browsers/chrome-152.0.7977.82/chrome npm run test:e2e --workspace @whatdo/web`: **3 passed (10.2s)**. Native capture→clarify→fields/tags→review→preset→complete; production offline reload/write→second-device sync; mobile validation/no horizontal overflow/rejection recovery. Ports are this orb's assignments, not portable constants.
- Fixed the observed offline Vite `Vary: Origin` cache miss using ignoreVary only on guarded same-origin static assets. Fixed test select locators to use accessible combobox names (label textContent included option strings).
- Inspected desktop Engage at 1440×1000 and mobile action inspector at 390×844 via screenshots: readable, no overlaps, mobile background navigation hidden. Review artifacts in `.amp/in/artifacts/`; browser tests verify behavior, screenshots only verify appearance.

## Continuation priorities / gaps

1. Finish a source-by-source parity audit and expand this inventory with any omitted native behavior. This checkpoint covers all major surfaces but does not claim exhaustive migration acceptance.
2. Resolve conversion semantics: native conversion preserves relationship endpoints unchanged; web `conversionMutations` deletes/recreates relationships with converted endpoint kind and removes action memberships. Tests currently cover the chosen web behavior. Determine whether this adaptation preserves intended product semantics or must match native exactly; add cross-client fixtures.
3. Exercise keyboard-only navigation/focus, screen-reader labels, filters/grouping, destructive cascades, relationship editing, empty/error states and cross-tab concurrency in browser; current three broad workflows are not exhaustive.
4. Verify manifest install/share/update behavior on actual mobile browsers and stale-shell upgrades. Closed-app reminder delivery remains explicitly unsupported; do not promise scheduled delivery with only a service worker.
5. Investigate deployment/auth/access assumptions with the retained backend before public hosting. This run used private orb/test services, did not implement authentication, push code or deploy publicly.
6. Consider longer replay logs and multi-client batches; no load/performance acceptance threshold has been established. Keep existing data-loss safeguards intact.

## Child work and handoff

One low-mode child, `T-01a074fc-862b-745d-af44-e4f9d24b0737`, supplied installable PWA assets (child-local commit `9bc300b`) via archive. Parent integrated them and extended precaching/versioning/offline correctness. Child did not own architecture or main.tsx. No server source changes; only service/proxy configuration changed. Main checkpoint commit and continuation thread are reported in the thread transcript. Transfer unpushed commits with a Git bundle; a new orb starts from origin, not this thread's local branch.

## Continuation audit — 2026-09-06

This section supersedes the conversion decision and verification gaps above where explicitly noted. The imported checkpoint was fast-forwarded from the source's unpushed bundle. The source subsequently split its checkpoint into six commits with the identical final tree; do not apply that series on top of this branch. Continuation changes can be cherry-picked onto that rewritten tip.

| Directly inspected native source | Finding and web outcome |
| --- | --- |
| `SharedModels/KindConversion.swift`, `SharedMutations/ConvertSemantics.swift`, `WorldState.swift:766–817` | Conversion moves the same UUID without rewriting typed link endpoints or memberships. Removed the web-only deletion/recreation batch. Tags survive action→project→action. A link's old typed endpoint can temporarily stop resolving while the entity is in the other kind: retained deliberately to match native, not silently reinterpreted. Unit and live Swift/Postgres round trips cover preserved IDs, endpoints and memberships. |
| `AppFeature/Clarify.swift:140–176` | Plain filing means Backlog, **not** a commitment to To do. Changed the primary clarify action to Backlog. Users explicitly promote in the status editor; browser test verifies Backlog stays out of Available, then promotion restores it. |
| `CaptureFeature/CaptureFeature.swift:35–91`, `App/iOS/ShareExtension/Sources/ShareViewController.swift:82–115` | Native capture is one trimmed title, with optional due/defer fields. Added native datetime controls under Add details and removed web-only newline-to-multiple-actions splitting. Shared title/text/URL remain together in one confirmed capture, not three unrelated actions. Mobile browser test verifies dates persist; share test verifies the complete title and no reopened share dialog after reload. |
| `PlanningFeature/PlanningTypes.swift:11–29`, `PlanningModel.swift:127–190` | Restored Available lens (To do + shared availability predicate) while keeping ancestor context. All/unfinished/finished, search and expand/collapse remain web controls. Browser test checks an unavailable item is pruned and its parent returns with eligible work. |
| `ReviewFeature/ReviewModel.swift` | Confirmed passive review badge, terminal exclusion, frozen session queue, skip and completion-time cadence semantics. Web explicitly asks Continue for a vanished/resolved entry rather than native automatic skipping; write failure does not advance the web queue. |
| `AppFeature/ContainerCreate.swift`, `ActionFields.swift`, `Settings.swift`; `ViewSpec/ConditionValues.swift`, `Evaluation.swift` | Confirmed Active area / On hold project defaults; atomic parent+status; action-scoped energy/effort; coefficient resets; optional-value filter semantics; stable sort, then limit, then grouping. Retained browser form adaptation rather than porting observable native models. Source-level audit is broader, not proof of exhaustive edge-case acceptance. |
| `ServerCore/Application+WhatDo.swift`, `SyncEndpoints.swift` | Router installs request logging, **not authentication**; push/pull operate on the supplied store with no user/workspace authorization boundary. Client author UUID is attribution, not authentication. Do not expose either Swift directly or `/api` publicly without an explicit access-control/deployment decision. |

Keyboard testing exposed two related modal defects: global Escape dismissed the underlying inspector, and passive effect cleanup restored focus too late. A modal now owns Escape; layout-effect cleanup closes it and restores the connected trigger before removal. The browser regression asserts Enter → dialog → Escape → inspector remains → trigger focused → Enter reopens. No extra dialog library.

### Continuation verification

- `WHATDO_INTEGRATION_SERVER=http://127.0.0.1:31621 npm --prefix typescript run check`: Prettier, types, no-unused lint, **27 core (including live server) + 7 store tests**, production build. Swift/Hummingbird and Postgres were run as managed orb services; no Swift source modifications.
- `WHATDO_WEB_URL=http://127.0.0.1:32618 CHROME_PATH=/home/user/.agent-browser/browsers/chrome-152.0.7977.82/chrome npm --prefix typescript run test:e2e --workspace @whatdo/web`: **6 browser workflows**. Added keyboard/focus and conversion round trip, offline same-device concurrent tabs, confirmed share payload, relationship cycle rejection/peer cleanup, and descendant deletion. Existing offline second-device, rejection recovery, review and preset workflows retained.
- Actual two-build service-worker upgrade checked with `agent-browser`: old shell remained controlled, new worker waited in `installed`, update notice appeared, and an open capture draft stayed unchanged. Navigating the sole tab away and reopening activated the new shell, removed the old versioned cache and retained the session draft. No forced reload or skipWaiting was added. New shell exposed Add details. This is a manual browser lifecycle check, not a simulated update event.
- Desktop and 390×844 expanded capture screenshots inspected using `view_media`: readable due/defer inputs and visible save/cancel, no clipping/overlap. Browser tests check date round trip and mobile document width; screenshots only establish appearance.

### Acceptance boundaries still requiring decisions or another environment

- Actual iOS/Android installation, OS share-sheet registration and standalone notification behavior need real target-browser/device acceptance. Manifest and service-worker browser checks are not substitutes for those tests.
- Reliable **closed-app** reminders remain unsupported. Open-app timers can also be throttled by browsers. Push/scheduling infrastructure or native integration needs an explicit product/deployment choice; nothing here claims alarm reliability.
- Public hosting is not authorized and is unsafe with the current unauthenticated shared store. Choose single-user authenticated gateway versus account-scoped server authorization before hosting; configure HTTPS, root-scoped shell assets and same-origin `/api` proxy, then test access boundaries. An orb portal's own login is not app authentication.
- Exhaustive native test translation, VoiceOver/TalkBack, large-log performance and every filter/grouping combination have not been certified. Existing model, live protocol and browser checks cover representative behavior, not all platform-specific acceptance. No Electron, push service, new server framework, push, merge or public deployment was introduced.
