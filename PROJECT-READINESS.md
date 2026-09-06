# WhatDo project readiness

**Audited:** 2026-09-06
**Direction:** TypeScript/PWA client on Linux; retained Swift/Hummingbird backend

## Bottom line

WhatDo has a functional, installable PWA and a tested local-first sync path. The core personal GTD
loop is implemented: capture, inbox clarification, planning, ranked engagement with an urgency
ledger, editing, relationships, presets, review, settings, offline persistence, and multi-client
convergence.

The project is ready for continued private dogfooding, not public deployment. The largest gaps are
deployment security, reliable closed-app reminders, target-device PWA acceptance, accessibility
and performance thresholds, and the declared 30-day daily-driver trial.

## Verified implementation

| Area                | Current behavior                                                                                                                                                                            |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Client              | React/Vite PWA with responsive navigation and a full-screen narrow-layout inspector.                                                                                                        |
| Capture             | One required title plus optional due/defer dates; keyboard and on-screen entry; Web Share Target payload requires confirmation.                                                             |
| Organize            | Inbox clarification, parent/container creation, statuses, tags, energy, dates, effort, conversion, cascade deletion, blocks and relates-to editing.                                         |
| Engage              | Search, saved editable presets, filters/grouping/limits, availability gating, deterministic ranking, and an eight-term urgency explanation.                                                 |
| Planning and review | Hierarchical planning lenses; review cadence, checklist, due badge, frozen session queue, skip, and mark-reviewed.                                                                          |
| Local-first storage | Atomic IndexedDB snapshot for ordered log, outbox, projection, cursor, rejections, and preferences; optimistic writes, offline reload, rollback/replay, Web Locks, and cross-tab broadcast. |
| PWA                 | Manifest, icons, versioned service-worker shell cache, offline shell/write support, waiting update notice, and no API-response caching.                                                     |
| Sync backend        | Linux Swift/Hummingbird push/pull API, server-ordered append-only mutations, validation, idempotency, Postgres migrations and projections.                                                  |
| Compatibility       | Swift canonical JSON fixture consumed by TypeScript plus a live all-entity protocol test against Hummingbird/Postgres.                                                                      |

## Current automated evidence

- `npm --prefix typescript run check`: formatting, typecheck, no-unused lint, **26 core tests +
  7 web-store tests** passed; one live protocol test skipped by design; production PWA built.
- `swift test`: **336 tests in 18 suites** passed on Linux.
- `just verify-live`: the required full gate; resets Postgres and combines Postgres fold tests,
  live TypeScript↔Swift protocol compatibility, and six Playwright production-preview workflows.
- GitHub Actions is Ubuntu-only. It runs the TypeScript gate first, then the complete backend,
  Postgres, protocol, and Chromium workflow with Postgres 16.4, Node 24, and Swift 6.2.4.

## Not release-ready

1. **Public hosting is unsafe.** The API has no authentication, authorization, tenant boundary, or
   application-level TLS assumptions. A client author UUID is attribution, not identity.
2. **Closed-app reminders are unsupported.** Browser timers and open-app notifications are not an
   alarm service. Reliable delivery needs web push/scheduled infrastructure or a separately
   justified platform integration.
3. **Device acceptance remains manual.** Actual installation, Web Share Target registration,
   standalone behavior, and service-worker upgrades need testing on intended iOS/Android/desktop
   browsers.
4. **Accessibility coverage is incomplete.** Keyboard dialog focus has a regression workflow, but
   screen-reader, contrast, zoom, and broad keyboard-only audits are not complete.
5. **Scale limits are undefined.** Replay remains intentionally simple; no accepted mutation-log
   size, startup-time budget, or long-running multi-client soak threshold exists.
6. **Product acceptance is unfinished.** The author has not recorded the 30 consecutive days of
   OmniFocus-free use required by the PRD.

## Deliberate architecture choices

- The PWA is authoritative. Native Swift clients and Apple-only build infrastructure were removed;
  rollback is available through Git history rather than dead in-tree code.
- Swift remains only because the current backend is implemented and well tested on Linux. Rewriting
  it in TypeScript is not required for a no-Mac workflow and should happen only for a measured
  maintenance or deployment benefit.
- IndexedDB remains one replayable atomic snapshot. Split it only after measured data size or replay
  time demonstrates the need.
- Electron is not part of the current architecture. Browser installation is the desktop path unless
  a concrete browser capability gap justifies adding another shell.

See [the roadmap](docs/roadmap.md) for prioritized next work and
[the cutover record](docs/pwa-parity-handoff.md) for what was preserved from the native client.
