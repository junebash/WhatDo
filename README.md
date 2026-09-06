# WhatDo

WhatDo is a local-first GTD progressive web app with a deterministic, explainable urgency engine.
The browser is the product client. It works offline, stores optimistic changes in IndexedDB, and
reconciles them through a Linux-hosted Swift/Hummingbird sync service backed by Postgres.

No Mac, Xcode, Tuist, native Apple target, or Electron shell is required.

## Architecture

```text
React/Vite PWA (IndexedDB + service worker)
        │  same-origin /api proxy
        ▼
Swift/Hummingbird sync API
        │  ordered mutations + projections
        ▼
Postgres 16
```

- `typescript/apps/web` owns the React UI, local persistence, optimistic outbox, sync client,
  cross-tab coordination, PWA shell, and browser workflows.
- `typescript/packages/core` owns runtime-validated protocol schemas and deterministic mutation,
  urgency, availability, view, lifecycle, review, and reminder behavior.
- `Sources/server`, `Sources/ServerCore`, and `Sources/ServerDatabase` own the retained backend.
  The other retained Swift modules define its protocol and deterministic fold.
- `Tests` verifies the backend, wire contract, and canonical fixture consumed by TypeScript.

See [the architecture](docs/architecture.md), [current readiness](PROJECT-READINESS.md), and the
[prioritized roadmap](docs/roadmap.md).

## Requirements

- Linux (other platforms may work, but Linux is the supported development and CI environment)
- Node.js 24 and npm
- Swift 6.2.4
- Just 1.38.0
- Docker with Compose

Versions are pinned in `.tool-versions`. The setup does not require secrets.

## Setup and development

```bash
npm ci --prefix typescript
swift package resolve

# Start Postgres, the backend, and the Vite development server.
# In an Amp orb this prints browser-accessible portal URLs.
amp orb services ensure
```

Outside an Amp orb, start the two processes separately:

```bash
just run-server
npm --prefix typescript run dev --workspace @whatdo/web
```

The Vite server proxies `/api` to `API_BASE_URL`, defaulting to
`http://127.0.0.1:8080`. Postgres defaults to a checkout-specific local port so concurrent
worktrees do not collide; inspect the resolved URL with `just --evaluate DATABASE_URL`.

Useful database commands:

```bash
just db-up       # start and wait for Postgres
just db-migrate  # apply migrations
just db-reset    # delete local data, recreate, and migrate
just db-down     # stop Postgres without deleting data
```

## Verification

```bash
just build       # production PWA + backend
just test        # TypeScript and Swift tests without live Postgres/browser checks
just check       # formatting/static checks, unit tests, and production builds
just verify-live # clean Postgres + backend parity + live protocol + Playwright preview workflows
```

`just verify-live` uses ports 8080 and 4173 and intentionally fails if either is occupied. It
deletes the checkout's local Postgres volume. CI runs the equivalent workflow against an ephemeral
Postgres service on Ubuntu.

The default TypeScript test skips one live protocol test; `just verify-live` enables it with
`WHATDO_INTEGRATION_SERVER`. Playwright always exercises a production `vite preview`, where the
service worker is enabled, rather than the development server.

## Deployment boundary

The current server has no authentication or account isolation. It is suitable only for local
development or a trusted, private, single-user deployment. Do not expose it publicly. Public
hosting requires HTTPS plus a decision between a single-user authenticated gateway and
account-scoped authorization throughout the mutation log and projections.

The PWA provides install metadata and a Web Share Target. Actual installation/share integration
depends on browser and operating-system support. Reminders are best-effort while the app is open;
reliable closed-app delivery is not implemented.
