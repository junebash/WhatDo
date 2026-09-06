# WhatDo

A local-first GTD application with a deterministic urgency engine. WhatDo is migrating from its
working SwiftUI macOS/iOS application to a shared React web/Electron client while retaining the
existing Swift/Hummingbird sync server during the client pivot.

## Current architecture

- `typescript/packages/core` — the Phase 1 TypeScript protocol/schema and projection-folding
  skeleton, validated against a Swift-generated fixture.
- `typescript/apps/web` — a React/Vite fixture viewer. IndexedDB, writes, and live sync are not
  implemented yet.
- `Sources/Server*` and `Sources/server` — the current Linux-capable Hummingbird server backed by
  Postgres 16.
- `App`, `Sources`, and `Tests` — the retained SwiftUI macOS/iOS clients and their shared Swift
  implementation. They remain the executable product specification during the pivot.
- Electron and the TypeScript server are planned but intentionally not scaffolded yet. See
  [`docs/linux-first-web-electron-pivot.md`](docs/linux-first-web-electron-pivot.md) for migration
  gates and compatibility constraints.

## System Requirements

- **Linux / Amp Orb:** Swift 6.2.4, Node.js 24, npm, Just 1.38.0, Docker with Compose
- **Native applications:** macOS 26.0 (Tahoe), Apple Silicon, Xcode with Swift 6.2, and Tuist
  4.83.0

Versions are pinned in `.tool-versions`. No secrets are needed for setup, builds, local Postgres,
or either local service. The server has no authentication and is suitable only for a trusted local
or private network; public hosting requires TLS and account-scoped authentication/authorization.

## Amp Orb quick start

Fresh Orbs run `.agents/setup`, which installs the pinned Linux toolchain, npm dependencies, Swift
package dependencies, Docker support, and the Postgres 16 image. `.agents/resume` repairs Docker
after wake. Both scripts are non-interactive and idempotent.

```bash
# Check every currently implemented Linux component.
npm --prefix typescript run check
swift build --product server

# Start Postgres, the Swift server, and the Vite web skeleton as supervised
# services. Use the portal URLs printed by this command.
amp orb services ensure
```

The full `swift test`, Tuist generation/builds, and native app targets require macOS because client
modules import Apple frameworks such as SwiftUI and UserNotifications. In an Orb, validate the
server with `swift build --product server` and its `/health` and `/sync/pull` endpoints; CI retains
the complete Swift suite on macOS. The Electron checks described by the pivot plan do not exist
until the Phase 3 Electron target does.

## Native macOS/iOS development

### 1. Install Tools

The project pins tool versions in `.tool-versions`. If you have `mise` installed:

```bash
mise install
```

Otherwise, install manually:

- **Swift 6.2.4**: Included with Xcode (verify with `swift --version`)
- **Tuist 4.83.0**: `brew install tuist@latest` (or `mise install tuist`)
- **Just 1.38.0**: `brew install just` (or `mise install just`)

### 2. Generate the Workspace

```bash
just generate
```

This generates the Tuist-managed `.xcodeproj` and `.xcworkspace` in `Derived/`.

### 3. Run the macOS App

```bash
just run          # the app alone (also: just run app)
just run both     # Postgres + server + app, torn down when the app quits
```

### 4. Run the Server

Start the local Postgres + Hummingbird server (`run server` brings Postgres up itself):

```bash
just run server
```

`just db-up` brings up Postgres via Docker Compose (pinned `postgres:16.4` image, named
volume, healthcheck) and waits until it reports healthy. Connection info is read from
`DATABASE_URL`, which defaults to `postgres://whatdo:whatdo@localhost:<port>/whatdo` — the
port is derived per-checkout from a hash of the repo path (DO-115), not always `5432`, so
that a second checkout (e.g. a `git worktree`) can run its own Postgres and `verify-slice`
at the same time without colliding on the container or the host port; `just db-up`/`just
--evaluate` print the resolved value. Override `DATABASE_URL`/`WHATDO_DB_PORT` in your shell
to point at a different instance. Since `psql` isn't installed locally, inspect the database
via `docker compose exec postgres psql -U whatdo -d whatdo` (run from the same checkout, so
Compose resolves the same per-checkout project).

Other db recipes: `just db-down` (stop, keep data), `just db-reset` (wipe volume, re-migrate),
`just test-postgres` (the opt-in `ServerDatabaseTests` Postgres suite).

**Running Postgres-backed tools outside `just`.** `WHATDO_DB_PORT`/`DATABASE_URL` are exported by
the Justfile itself, so they only reach processes a `just` recipe launches. Anything that talks to
Postgres from *outside* `just` — Xcode's test navigator, an Xcode scheme's `run-server`/tests, a
bare terminal `swift test --filter Postgres` or `psql` — needs `DATABASE_URL` exported into that
tool's own environment first, or it silently falls back to `PostgresDatabase.swift`'s default
`localhost:5432`, which this checkout's container doesn't publish on. Get the resolved value with:

```bash
just --evaluate DATABASE_URL
```

then export it in the shell that launches Xcode/the tool (`set -x DATABASE_URL <value>` in fish,
matching this repo's shell — see the Justfile for why the port isn't a fixed `5432`), or set it as
a custom environment variable on the relevant Xcode scheme so it's available to that run/test
action without touching your shell's own environment.

## Project Structure

- `docs/` — PRD, discovery notes
- `design_handoff_whatdo_macos/` — design reference (for future UI)
- Source code generated by Tuist from Swift Package Manager modules

## Global capture shortcut

Press **⌥Space** (Option-Space) from anywhere — even while another app is
frontmost — to summon WhatDo's quick-capture sheet (PRD §8.7). It's registered
via the Carbon Event Manager's `RegisterEventHotKey`, which (unlike `NSEvent`'s
global keyboard monitor) needs no Accessibility/Input-Monitoring permission, so
it works immediately inside WhatDo's App Sandbox with no setup step. There is no
in-app way to remap it yet.

| Shortcut | Action |
|---|---|
| ⌘N | Quick capture (WhatDo frontmost) |
| ⌥Space | Quick capture, system-wide — works even when WhatDo isn't frontmost |

If ⌥Space doesn't seem to do anything, something else on your Mac has claimed
it — most likely Siri's optional "Hold ⌥Space to talk to Siri" trigger (System
Settings → Siri). Disable that trigger and WhatDo's summon will start working.
⌘N and the on-screen Capture button always work regardless.

**Known limitation:** if every WhatDo window has been closed, the shortcut can't
yet summon one back — reopen the app (Dock/Spotlight) first.

## Development

See the Justfile for available commands:

```bash
just --list
```

## Verify Setup

After installation, confirm the workspace builds:

```bash
just generate && just build
```

All three tools should run without errors.

## "MVP works" checklist (PRD §8.11 acceptance loop)

This is the repeatable proof that the whole vertical slice holds together: an
action created on the client syncs through the append-only, server-ordered
mutation log into Postgres, persists, reloads on relaunch, appears on a second
client, and stays urgency-sorted with a user-set coefficient.

### Automated (steps 1, 2, 4, 5)

The `IntegrationTests` suite drives the real `AppFeature` / `SyncEngine` client
stack (`ApiClient.live` + an on-disk SQLite store) against a **live** server
process (real Hummingbird + Postgres). It is opt-in: it only runs when
`WHATDO_INTEGRATION_SERVER` names a reachable server, so a normal `swift test`
skips it.

```bash
just verify-slice
```

`verify-slice` resets Postgres, boots the server, and runs the suite, which
asserts:

1. **Create → appears in list.** Two actions are created through the list
   model; both show up in the engage list immediately (optimistic write), then
   push to the server (2 mutations accepted).
2. **Set a coefficient → reorders by urgency.** With default coefficients the
   high-priority action ranks first; bumping the low-priority coefficient above
   high's flips the order — recomputed, never stored.
4. **Quit/relaunch → state reloads, order preserved.** Reopening the same
   on-disk store reloads the materialized projection with the urgency order
   intact.
5. **Second client → sees it (pulled/replayed).** A brand-new store that never
   saw the writes syncs, pulls and replays the server log, and reconstructs the
   same urgency-sorted state — proving the server is the source of truth.

### Manual confirmation (step 3 — Postgres, and the actual GUI)

**Step 3 — confirm it reached Postgres.** After `just verify-slice` (or any run
against the live server), inspect the append-only log and the materialized
projection (`psql` isn't installed locally, so go through the container):

```bash
docker compose exec postgres psql -U whatdo -d whatdo \
  -c "SELECT sequence, entity_kind FROM mutation_log ORDER BY sequence;" \
  -c "SELECT title, status, priority, tombstoned FROM actions ORDER BY created_at;"
```

You should see the server-ordered `mutation_log` rows (create-action,
set-fields, coefficient) and the materialized `actions`.

**The GUI loop — requires manual confirmation.** The macOS window itself is not
scriptable here, so the on-screen loop is confirmed by hand. Exact steps:

1. `just run server` — start Postgres + boot the sync server (one terminal).
2. `just run` — launch the macOS app (in a second terminal). (Or replace both
   steps with a single `just run both`, which tears the server down when the
   app quits.)
3. In the app: type a title, click **Add** → the row appears in
   *Engage — urgency sorted*.
4. Add a second task; set the two rows to different priorities via the row
   picker → the higher-priority one sorts to the top.
5. In *Priority coefficients*, raise the lower task's priority coefficient above
   the higher one's → the list reorders live.
6. Click **Sync now** (toolbar) → the summary line reads
   "Synced — N pushed, 0 pulled".
7. Confirm Postgres received it (the `psql` command above).
8. Quit the app (⌘Q) and `just run` again → the tasks and order reload.
9. Run a second `just run` instance → the same tasks appear there too.
