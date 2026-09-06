# Linux-first web and Electron pivot

**Status:** In progress — Phase 1 skeleton implemented; fixture coverage and live-server
compatibility are not yet complete

**Goal:** Make Linux the default development and CI environment while preserving WhatDo's
local-first behavior and providing a desktop experience through Electron.

## Decision in one sentence

Build a TypeScript web client against the existing Swift sync server, wrap that same client in
Electron, and port the server only after the replacement client proves the product pivot.

This is a product/platform pivot, not a source-to-source rewrite. The migration must remain
shippable at every stage, and the current Swift implementation remains the executable
specification until its replacement passes the same acceptance workflows.

## Target outcome

- Linux is sufficient for domain, UI, sync, server, database, and Electron development.
- The browser and Electron renderers run the same application code.
- Both clients are local-first and use the existing append-only mutation protocol.
- Electron adds only capabilities browsers cannot provide: a global shortcut, quick-capture
  window, native notifications, deep links, and desktop packaging.
- A TypeScript server eventually replaces Hummingbird without changing client-visible sync
  semantics or requiring an immediate Postgres migration.
- macOS is used only for final Electron packaging/signing and a small native-integration smoke
  suite. It is no longer required for routine development or most CI.

## Non-goals

- Do not preserve SwiftUI layouts component-for-component.
- Do not port every Swift type before a usable TypeScript slice exists.
- Do not build separate browser and Electron frontends.
- Do not introduce GraphQL, microservices, an ORM, WebSockets, or a generic plugin system.
- Do not port the already Linux-capable Swift server first.
- Do not promise iOS feature parity. The Share Extension remains in the Swift app unless a later
  product decision funds a mobile replacement.

## Target architecture

```diagram
┌───────────────────────────────────────────────────────────────────┐
│ Shared React application                                          │
│ capture · inbox · planning · engage · review · settings           │
│                                                                   │
│ TypeScript domain rules · IndexedDB projections/outbox · sync     │
└───────────────────────────────┬───────────────────────────────────┘
                                │
                  ┌─────────────┴─────────────┐
                  │                           │
          ┌───────▼────────┐          ┌──────▼─────────────┐
          │ Web browser    │          │ Electron renderer  │
          │ browser APIs   │          │ no Node privileges │
          └───────┬────────┘          └──────┬─────────────┘
                  │                           │ narrow IPC
                  │                    ┌──────▼─────────────┐
                  │                    │ Electron main      │
                  │                    │ hotkey · windows   │
                  │                    │ notifications      │
                  │                    └────────────────────┘
                  │
                  └──────────────┬──────────────────────────┐
                                 │ HTTPS JSON               │
                         ┌───────▼────────┐
                         │ Sync server   │
                         │ Swift first,  │
                         │ TypeScript    │
                         │ after parity  │
                         └───────┬────────┘
                                 │ transaction
                         ┌───────▼────────┐
                         │ Postgres       │
                         │ mutation log + │
                         │ projections    │
                         └────────────────┘
```

### Runtime boundaries

#### Shared TypeScript core

One package owns the data structures and deterministic behavior used on both sides of the sync
boundary:

- mutation and sync DTO schemas, including runtime validation;
- mutation validation and projection folding;
- urgency, availability, visibility, and view evaluation;
- stable ordering and date/time rules;
- protocol fixture encoding and decoding.

It contains no React, Electron, browser, SQL, or HTTP code. Runtime schemas are the source of
TypeScript types so untrusted network and IPC data is validated rather than cast.

#### Web application

Use React with Vite. Keep application state in IndexedDB, not in a server-rendering framework or
an Electron-only database. The web app owns:

- React views and interaction state;
- IndexedDB tables for projections, ordered server mutations, pending outbox mutations, and the
  pull cursor;
- optimistic local writes and rollback/replay;
- push-then-paged-pull synchronization;
- browser notification behavior where supported.

Use Dexie for IndexedDB transactions. A local mutation must update its materialized projection
and enter the outbox in one transaction, matching the current SQLite invariant.

Do not add a service worker initially. IndexedDB already supplies offline data and optimistic
writes; add cached offline application startup only if browser installation becomes a product
requirement.

#### Electron shell

Electron loads the production web bundle. The main process owns only native capabilities:

- register the global capture shortcut;
- create/focus the main and quick-capture windows;
- deliver native notifications;
- handle application lifecycle and deep links;
- expose version/platform information needed by the UI.

The renderer remains sandboxed with context isolation enabled and Node integration disabled. A
small preload script exposes named operations through `contextBridge`; it does not expose generic
IPC, filesystem, shell, or process access.

The Electron renderer uses the same IndexedDB implementation as the browser. Do not create a
second SQLite client store unless IndexedDB is shown to fail a measured durability or performance
requirement.

#### TypeScript server

Port the server last using Node, Fastify, `pg`, and explicit SQL. Preserve the current two-endpoint
contract:

- `POST /sync/push`
- `POST /sync/pull`

The server validates a batch before assigning sequence numbers. Accepted mutations are appended
to `mutation_log` and folded into Postgres projections in one transaction. Duplicate mutation IDs
remain idempotent; rejected mutations never materialize; pull pages remain ordered and capped at
500.

Avoid an ORM: the existing schema and transaction semantics are small, explicit, and more
important than object mapping convenience. Exactly one implementation owns database migrations
during the transition.

## Contracts that cannot drift

The TypeScript implementation must preserve these existing invariants:

1. `Mutation` is the canonical replayable wire unit. Locally created mutations have no server
   sequence; accepted mutations receive one total server order.
2. Every pushed mutation ID appears in exactly one of `accepted` or `rejected`.
3. Mutation IDs are idempotency keys.
4. Local projection updates and outbox insertion are atomic.
5. Sync pushes pending writes, applies acknowledgements/rejections, then performs paged pulls.
6. Applying server state advances the cursor and then re-folds still-pending local writes so the
   optimistic view survives a pull.
7. Tombstones are terminal. Membership/link entities retain their current add/remove semantics.
8. Urgency and availability are derived, never persisted.
9. View evaluation preserves the existing visibility, scoring, filtering, stable sorting, limit,
   and grouping order.
10. UUID representation, enum JSON shape, omitted versus null fields, date precision/timezone,
    floating-point behavior, and tie-breaking are protocol behavior—not implementation details.

Before implementing these rules in TypeScript, commit representative JSON fixtures and expected
world states generated by Swift. Both implementations must run against the same fixtures. This is
cheaper and more reliable than translating the Swift tests line by line.

## Minimal repository shape

Keep the pivot beside the working Swift system until cutover:

```text
typescript/
  package.json             # npm workspaces and shared commands
  packages/core/           # schemas, folds, urgency, view evaluation
  apps/web/                # React app, IndexedDB, sync client
  apps/electron/           # main process and preload; consumes web build
  apps/server/             # added only when the server-port gate is met
```

Use npm workspaces and the current supported Node LTS. Do not add a monorepo orchestrator until
plain workspace scripts are observably inadequate.

## Migration plan

### Phase 0 — Fix the pivot boundary

1. Decide whether the target is personal/self-hosted or publicly hosted multi-user software.
2. Declare the current sync JSON and Postgres schema protocol v1.
3. Record the ten existing product acceptance workflows as the replacement acceptance bar.
4. Keep the Swift application releasable; stop adding broad new product surface during the spike.

**Exit:** product scope and protocol compatibility are explicit. If public hosting is selected,
account isolation and authentication are required before public deployment, but they do not block
the local vertical slice.

### Phase 1 — Prove cross-language semantics

1. Export compact Swift-generated fixtures covering every mutation operation, rejection reason,
   tombstone/link case, sync DTO, urgency calculation, and view ordering rule.
2. Implement only enough TypeScript core to decode, validate, fold, and evaluate those fixtures.
3. Run TypeScript unit/fixture tests on Linux.
4. Add a compatibility test that talks to the running Swift server and completes one push/pull.

**Exit:** TypeScript reproduces the canonical world state and ordering for all fixtures and can
sync with the current server. Failure here stops the pivot before UI investment.

### Phase 2 — Build one useful web vertical slice

Implement the smallest dogfoodable path:

1. bootstrap IndexedDB and a device ID;
2. pull existing server state;
3. capture an action optimistically;
4. display Inbox and urgency-sorted Engage lists;
5. edit title/priority/dates and complete an action;
6. push, reject/rollback if necessary, and paged-pull;
7. reload offline and retain pending writes;
8. reconnect and converge with a second client.

Use the Swift server and existing Postgres database throughout this phase. Do not port settings,
reviews, tags, container editing, or visual polish yet.

**Exit:** the automated vertical slice passes on Linux Chromium, and the author can use the web
client for the basic capture-to-completion loop for one week without state loss or divergence.

### Phase 3 — Add the thin Electron shell

1. Load the same web build in a sandboxed renderer.
2. Add the global shortcut and quick-capture window through narrow preload APIs.
3. Add native notifications and deep-link handling only if needed by current workflows.
4. Run renderer and main-process tests on Linux.
5. Add one macOS job for packaging/signing plus manual smoke checks of hotkey, notifications,
   focus, quit/relaunch persistence, and deep links.

**Exit:** Electron adds desktop behavior without forks in domain, storage, sync, or React code.

### Phase 4 — Reach product replacement parity

Move workflows in user-value order rather than file-for-file order:

1. capture, Inbox clarification, and container creation;
2. Engage, action editing, urgency ledger, and presets;
3. areas/projects, Planning, relationships, and tags;
4. Reviews, settings, coefficient and energy management;
5. accessibility, keyboard navigation, error visibility, and responsive layouts.

For each workflow, compare behavior against the Swift app and then stop changing that Swift
surface. Reuse semantic HTML and native controls before building custom components.

**Exit:** all applicable desktop/web acceptance workflows pass, including offline restart,
rejection rollback, two-client convergence, keyboard-only operation, and screen-reader basics.

### Phase 5 — Port the server

Start only after the TypeScript client is accepted as the product direction.

1. Implement the v1 endpoints against the existing Postgres schema.
2. Run both servers against the same protocol fixtures and isolated copies of the same database
   seed.
3. Compare accepted/rejected results, assigned ordering, pull pages, and every materialized table.
4. Run the existing vertical slice once against Swift and once against TypeScript.
5. Deploy the TypeScript server to a staging environment, migrate no schema initially, and test
   Swift and TypeScript clients against it.
6. Switch production only after a backup/restore rehearsal and a rollback path are proven.

Never run both servers as concurrent migration owners or sequence allocators against one live
database.

**Exit:** both old and new clients converge through the TypeScript server, and Postgres results
match the Swift implementation.

### Phase 6 — Cut over deliberately

1. Require Swift clients to sync all pending mutations before migration.
2. Treat server state as canonical; do not write a direct Swift-SQLite-to-IndexedDB converter
   unless unsynced local-only data is found in practice.
3. Offer a JSON export/import fallback for recovery if needed.
4. Run the replacement acceptance walk and a defined dogfood period.
5. Archive the Swift UI only after the Electron release is usable and rollback is no longer
   required. Keep the Swift tag and fixtures as compatibility evidence.

The iOS app and Share Extension receive a separate keep/retire/replace decision. They must not
silently disappear as a side effect of the desktop pivot.

## CI and development environments

### Linux — required on every change

- formatting and TypeScript checking;
- core fixture tests;
- browser storage/sync tests;
- Postgres server integration tests;
- Chromium end-to-end vertical slice;
- Electron main/preload tests and a Linux smoke launch;
- production web and Electron builds.

### macOS — narrow release gate

- Electron packaging, signing, and notarization;
- global shortcut, notification, focus/window, deep-link, and persistence smoke tests;
- Safari smoke test if Safari is a supported browser;
- retained Swift tests only while Swift clients or server remain supported.

This reduces Mac usage; it does not eliminate it. Shipping a macOS desktop application always
requires final testing and signing on macOS.

## Hosting and security decision

The current server is suitable for local development, not a public web application. Before public
hosting, add TLS at the deployment edge and account authentication/authorization. Every mutation,
log query, cursor, and projection must be scoped to an account; adding login only at the HTTP
handler would expose the global mutation log.

For a personal or self-hosted first release, bind the service privately and defer multi-tenancy.
Do not design both modes in advance.

## Stop/go gates

Stop the pivot if any of these fails:

- TypeScript cannot reproduce mutation, urgency, and view fixtures exactly.
- IndexedDB cannot preserve atomic outbox/projection behavior under forced reload and quota/error
  tests.
- The basic web slice is not materially cheaper or faster to develop on Linux.
- Electron's memory, startup time, accessibility, or native integration is unacceptable for daily
  use.
- Losing or separately maintaining iOS capture breaks the product's core value.

Proceed to server replacement only when the client pivot has passed those gates. The server port
does not create Linux-first development—the web client already does—so it must justify itself on
maintenance or operational grounds.

## First milestone

The first milestone is intentionally narrow: TypeScript core fixtures plus a browser page that
pulls existing actions, captures one action offline, displays its optimistic projection, and later
syncs it through the unchanged Swift server. Nothing else should be ported until that loop works.
