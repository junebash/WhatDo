# WhatDo project readiness

**Audited:** 2026-09-05 (America/Los_Angeles)  
**Revision:** `728191b` plus the documentation corrections shipped with this report

## Bottom line

WhatDo is approximately **85% complete as a personal v0.5 MVP**. It is a real,
working local-first application rather than a prototype shell: the repository
contains macOS and iOS clients, a Share Extension, SQLite persistence, an
urgency engine, sync, a Hummingbird server, and a Postgres materialization.

It is closer to **65% complete as a generally distributed product** because
deployment, authentication/TLS, signing and packaging, accessibility polish,
and the project's own real-world acceptance period remain unfinished.

## What was verified

- The macOS app compiled successfully with macro validation skipped and code
  signing disabled, then launched as a running `WhatDo` process. The normal
  local build reached signing and stopped because this machine has no matching
  `com.junebash.WhatDo` Mac App Development provisioning profile; this was not
  a source-code failure.
- The iOS app and embedded Share Extension compiled successfully for an iPhone
  17 Pro simulator with normal local ad-hoc signing.
- The signed simulator app launched without the temporary-storage warning,
  obtained its `group.com.junebash.WhatDo` App Group container, created
  `SQLiteData.db`, and seeded one preset plus three energy options.
- A parallel audit ran `swift test`: **867 tests across 52 suites passed**.
  The four environment-gated live-server integration tests and opt-in Postgres
  suite were not rerun locally during this audit.
- CI does run the full Swift package suite, a dedicated mutation-parity gate,
  the live server/Postgres vertical slice, and the opt-in Postgres fold-parity
  tests (`.github/workflows/ci.yml`). It does not build the Tuist application
  targets, lint, archive, sign, notarize, or publish artifacts.
- `git diff --check` passed for the documentation changes accompanying this
  report.

## Implemented product surface

| Area | State | Notes |
|---|---|---|
| Application shell | Working | Native macOS split view/inspector and an iOS five-tab shell. |
| Capture | Working | Toolbar and keyboard capture, defer/due fields, and macOS global Option-Space registration. |
| Inbox and clarify | Working | Triage, filing into containers, inline container creation, and conversion to project. |
| Engage | Working | Optimistic task creation, preset filtering, urgency sorting, priority changes, completion, deletion, and manual sync. |
| Action editing | Working | Title, status, parent, dates, time, energy, tags, and a complete urgency ledger. |
| Areas and projects | Mostly working | Create, rename, reparent, activate/on-hold, inspect, and cascade-delete are present. Terminal-state recovery is not. |
| Planning | Working | Expandable hierarchy, availability filter, selection, inspection, and completion. |
| Reviews | Working | Cadence/checklist configuration, due counts, sessions, skip, and mark-reviewed. |
| Tags and settings | Working | Tag management, coefficient tuning, energy option management/reordering, and notification toggles. |
| Persistence and sync | Working locally | Transactional SQLite outbox/projections, paginated sync, rollback/replay, Hummingbird API, and Postgres storage. |
| iOS Share Extension | Implemented | Still needs the documented locked-phone, real-device acceptance test. |

## Highest-impact remaining work

1. **Finish preset management.** Selecting presets works, but opening Configure
   displays the user-visible message “Preset editing arrives with DO-99.” There
   is no create/edit/delete/reorder UI for flexible perspectives.
2. **Complete the relationship editor.** Blocks and relates-to records are
   persisted and consumed by ranking/planning, but users cannot create or
   remove those relationships in the app.
3. **Finish container lifecycle controls.** Active and On Hold are wired, but
   finished/cancelled projects cannot be reopened and retired areas cannot be
   reactivated from the current UI.
4. **Make sync deployable.** The client defaults to plain HTTP at
   `127.0.0.1:8080`; the server/Postgres path has no user authentication and
   Postgres TLS is disabled. This is adequate for local development, not a
   public or multi-user deployment.
5. **Improve failure visibility.** Notification authorization/scheduling
   failures are swallowed, and global-hotkey registration failures are only
   logged. The on-screen capture button and Command-N remain functional.
6. **Close known UI/accessibility defects.** The shipped design tokens are
   stronger than their use in screens. Current visible issues include generic
   system-blue styling, ambiguous inline “None” priority controls, cramped
   coefficient rows, content under the iOS floating tab bar, a crowded
   Planning toolbar, and documented VoiceOver/contrast concerns.
7. **Run the actual release bar.** The repository's declared v0.5 exit remains
   the ten-workflow end-to-end acceptance walk plus 30 consecutive days of
   OmniFocus-free dogfooding and real-data coefficient tuning
   (`docs/roadmap.md`, P19).

## Operational risks and limitations

- Failure or a 15-second timeout while opening the App Group store moves the
  session to a throwaway database. The warning is prominent and honest, but
  writes in that session are intentionally not persisted and there is no
  in-session retry/hot-swap.
- Notification settings can appear enabled even when authorization was denied
  or scheduling failed, because those errors do not reach the UI.
- No SwiftUI/XCUITest suite was found. The large test suite gives strong model,
  persistence, mutation, urgency, and server confidence, but navigation,
  sheets, focus, Dynamic Type, VoiceOver, and rendering remain largely manual.
- The checked-in roadmap and July status report contain stale completion data.
  Current source and CI should be treated as authoritative where they conflict.

## Screenshots reviewed

- [Fresh signed simulator launch and notification request](https://ampcode.com/user-content/artifacts/7ff7efc4b3bd0d327cdd8bf95428ee0175d4ac473a12acaff812e15be5dc68d7-file.png)
- [Fresh unsigned-build temporary-storage fallback](https://ampcode.com/user-content/artifacts/bcb6a4e3ea5ff95cee51ce2ef8a7899c86fdff9c92c0a1daceae18d257142d70-file.png)
- In-repository populated screens: `docs/design-pass-screenshots/`

The fresh signed launch demonstrated the intended persistent App Group path and
the first-run notification prompt. The unsigned launch deliberately lacked the
App Group entitlement and demonstrated the degraded-mode warning. Existing
populated screenshots were used to inspect Engage, Inbox, Planning, Review,
Tags, Settings, and the action inspector because this runner did not have
assistive-control permission to navigate the simulator or Screen Recording
permission to capture the macOS window.

## Documentation correction made with this audit

The obsolete comments claiming the package targets and macOS window were empty
skeletons were corrected in `Package.swift` and `Project.swift`. No equivalent
stale “empty skeleton/shell/window” claim remains in nearby configuration or
documentation.
