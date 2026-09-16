# Architecture

## Direction

WhatDo is a TypeScript progressive web app backed by a Linux-capable Swift sync service and
Postgres. The PWA is the only product client. A Mac, Xcode, native Apple application, and Electron
are not part of the development or delivery architecture.

```text
┌───────────────────────────────────────────────────────────────┐
│ React/Vite PWA                                                │
│ UI · IndexedDB snapshot/outbox · sync · service worker        │
├───────────────────────────────────────────────────────────────┤
│ @whatdo/core                                                  │
│ runtime schemas · mutation fold · urgency · views · lifecycle │
└──────────────────────────────┬────────────────────────────────┘
                               │ HTTPS JSON in a deployment
                               │ /api proxy during development
                    ┌──────────▼──────────┐
                    │ Swift/Hummingbird  │
                    │ /sync/push · /pull │
                    └──────────┬──────────┘
                               │ one transaction
                    ┌──────────▼──────────┐
                    │ Postgres           │
                    │ log + projections  │
                    └─────────────────────┘
```

## Client boundaries

`typescript/packages/core` contains no React, IndexedDB, SQL, or server code. It owns validated
wire shapes and deterministic behavior: projection folding, mutation construction, urgency,
availability, views, review dates, reminders, lifecycle, relationships, and cascade semantics.
Zod schemas validate untrusted protocol data and provide the TypeScript types.

`typescript/apps/web` owns React views and browser integration. Its store keeps the sequenced log,
optimistic outbox, pull cursor, materialized world, rejected edits, and local preferences in one
atomic IndexedDB record. Server state is folded first and pending local mutations are replayed on
top, preserving optimistic state across pulls. Web Locks serialize synchronization and
BroadcastChannel refreshes sibling tabs.

The IndexedDB record has an app-level format version independent of the database version. The app
validates it before use and migrates sequentially in one atomic transaction. Format 1 supports the
original unversioned record as its previous format; newer unsupported or malformed records remain
untouched and can be exported from the startup recovery screen.

Settings exports a timestamped envelope around that versioned snapshot. Import validates and
rebuilds the projection before showing a summary, then requires confirmation before atomically
replacing this browser's snapshot. Existing raw snapshot exports remain importable. Author identity,
pending and rejected mutation IDs, preferences, and the pull cursor are preserved so normal startup
sync can submit unsynced edits and pull server mutations newer than the backup.

Each release supports its current local format and the immediately previous format. Open WhatDo
once after each update so sequential migrations run; skipping multiple releases may require
installing an intermediate version before opening preserved local data.

The service worker caches only versioned static shell assets. It does not cache API responses or
force an update over an active draft. This is an offline client, not a server-rendered site.

## Backend boundary

The retained Swift package builds and tests on Linux. `ServerCore` exposes health, push, and pull;
`ServerDatabase` owns Postgres migrations, the append-only mutation log, and projections. Shared
Swift model/mutation/API modules are retained because server validation and materialization use
them directly. They are backend code, not a dormant native client.

TypeScript and Swift intentionally overlap at the protocol/domain boundary. Compatibility is
checked two ways:

1. Swift generates the canonical `typescript/packages/core/fixtures/action-slice-v1.json` wire
   fixture, which TypeScript decodes and folds.
2. The live TypeScript protocol test pushes and pulls all entity kinds through the real
   Hummingbird/Postgres stack, including idempotency and rejection behavior.

A backend rewrite is not a prerequisite for Linux development. Consider one only if it removes a
demonstrated operational or maintenance cost, and preserve these checks during any transition.

## Protocol invariants

1. A mutation is the replayable wire unit. Clients create UUIDs offline without a server sequence;
   accepted mutations receive one total server order.
2. Each pushed mutation ID is accepted or rejected, and duplicate IDs are idempotent.
3. Local projection changes and outbox insertion are atomic.
4. Sync pushes pending writes, handles acknowledgements/rejections, then pulls ordered pages.
5. Tombstones are terminal; cascades and reference cleanup are explicit mutations.
6. Urgency and availability are derived and never synchronized.
7. UUID spelling, enum JSON shape, null versus omission, date precision/timezone, floating-point
   behavior, and stable tie-breaking are contract behavior.

## Deployment boundary

The current server has one unscoped store and no authentication. It must remain local or behind a
trusted private boundary. A public deployment requires HTTPS and one explicit security model:

- a single-user authenticated gateway, or
- account-scoped authorization applied to mutations, cursors, log reads, and every projection.

Adding login only at the route handler is insufficient because the underlying mutation log is
currently global.

## Deliberate non-components

- **Native clients:** removed; Git history is the rollback mechanism.
- **Electron:** omitted; the installable browser client is sufficient until a concrete capability
  requirement proves otherwise.
- **TypeScript server:** not planned by default; the retained backend already meets the no-Mac
  requirement.
- **ORM, GraphQL, WebSockets, microservices:** no current requirement.
