# WhatDo

A daily to-do PWA. Plan today, push things to another day or the backlog, and
each morning decide what happens to whatever didn't get done.

```sh
npm install
npm run dev        # http://localhost:5173
npm test
npm run build      # typecheck + production build with service worker
npm run server     # sync server on :3000 (bun); `npm run dev` proxies /sync to it
npm start          # build, then serve the app and sync from one process
```

## Running the server

`bun server/main.ts` is the whole backend: one process that serves `dist/` and a
websocket at `/sync`, storing everything in one SQLite file. Run it anywhere
Bun runs (a headless Mac, a small VPS, a Fly machine with a volume). Put it
behind HTTPS (e.g. Tailscale Serve or Caddy) so the PWA can install.

- `PORT` (default `3000`), `DB` (SQLite path, default `whatdo.db`)
- Back up by copying the `DB` file.
- `HOST` (default `0.0.0.0`) to bind only to loopback behind a proxy.
- Entries are end-to-end encrypted with the device's sync key; the server can't
  read tasks. It does accept a new store from anyone who can reach it, so keep it
  on a private network or behind auth.

## Fly.io

Production is **https://junebash-whatdo.fly.dev**, running this app (deployed
Nov 2026; the old Swift/Postgres version is gone, and `junebash-whatdo-db` is
its leftover database, unused). A GitHub "Sign In" page there is the auth gate,
not the old app.

Seeing different tasks on different devices? Each device makes its own sync key
on first launch, and each key is a separate store on the server. Copy the key
from the Sync tab on one device and paste it on the others.

`fly deploy --remote-only` ships `junebash-whatdo.fly.dev`. oauth2-proxy is the
only public listener and admits only GitHub user `junebash`
(`deploy/oauth2-proxy.yaml`); the app server listens on loopback. SQLite lives
on the `whatdo_data` volume at `/data`. The machine stops when idle and wakes on
the next request. The GitHub OAuth app's client ID and secret and the cookie
secret are Fly secrets (`OAUTH2_PROXY_*`).

## MCP (Claude and other LLMs)

The server can expose a remote MCP endpoint at `/mcp` with `list_tasks`,
`add_task`, `rename_task` and `move_task`, protected by OAuth. It's off by
default. Turn it on with:

- `WHATDO_SYNC_KEY`: from the app's Sync tab
- `WHATDO_MCP_PASSWORD`: what you'll type to approve a connection (12+ characters)
- `TZ`: your time zone (e.g. `America/Los_Angeles`), so "today" is your today

Then add `https://<your-server>/mcp` as a custom connector in claude.ai
(Settings → Connectors) or any MCP client. It opens a WhatDo page asking for the
password, and the client then keeps a token. Changing the password signs out
every connected client. claude.ai has to reach the server, so it needs a public
HTTPS address (e.g. Tailscale Funnel, Caddy, Fly).

The endpoint works like another device: it holds the sync key and syncs with
the server over `/sync`, so stored entries stay end-to-end encrypted. The
tradeoff is that the server process now has the key in memory.

## Feature flags

Flags live in [WhatFeature](https://github.com/junebash/WhatFeature). The
`whatfeature` CLI reads these env vars (set them as Amp secrets/env vars for
orbs; `.agents/setup` builds the CLI):

- `WHATFEATURE_URL`: the server, e.g. `https://whatfeature.fly.dev`
- `WHATFEATURE_TOKEN`: an admin token (`wf_admin_…`); never ship it in the app
- `WHATFEATURE_PROJECT`: the project, e.g. `whatdo`

```sh
whatfeature flags create dark-mode --description "Dark mode"
whatfeature config rollout dark-mode on=10 off=90 -e dev
whatfeature evaluate --all -e dev --targeting-key user-123
whatfeature config disable dark-mode -e dev   # kill switch
```

In the app, `flag("dark-mode", false)` from `src/ui/flags.ts` returns the
flag's value (reactively), or the default until flags load, offline, or when
the flag is off or missing. The browser fetches them once at launch straight
from WhatFeature's OFREP endpoint, using values baked in at build time:

- `WHATFEATURE_EVAL_TOKEN`: an evaluation token (`wf_eval_…`, public,
  read-only, one environment): `whatfeature tokens create --name web -e prod`.
  The orb's token is for `dev`. Without it, every flag reads its default.
- `WHATFEATURE_URL`: optional, defaults to `https://whatfeature.fly.dev`.

Only those two are exposed to the app (`envPrefix` in `vite.config.ts`); the
admin `WHATFEATURE_TOKEN` never is.

## How it fits together

```
src/domain   pure: dates, tasks, events, and the reducer that folds events into a TaskBook
src/store    TaskStore — the only module that touches persistence
src/ui       Solid components + atoms that bridge Effect into Solid
```

- **Every change is an event** (`TaskCreated`, `TaskRenamed`, `TaskMoved`) in a
  local journal (IndexedDB, via Effect's `eventlog`). The task list you see is
  a projection of that journal, rebuilt on startup.
- **A task's state is its placement**: `Scheduled(date)`, `Backlog`,
  `Done(date)`, or `Canceled`. Defer, carry over, backlog, cancel, complete and
  reopen are all one `move`. Any placement can move to any other, so there are
  no illegal transitions to guard against.
- **Rollover is a query, not a job.** Open tasks scheduled before today show up
  under "From earlier" until you decide. Nothing runs at midnight except the
  date changing.
- **Sync** works like Linear's: writes apply locally first, then upload; the
  server gives each entry a sequence number and pushes new entries to every
  connected device, and a device that was away resumes from the last sequence
  it saw. It's Effect's `EventLogRemote` + `EventLogServerEncrypted`, wired up
  in `src/store/Storage.ts` and `server/main.ts`. Concurrent edits resolve by
  replaying in timestamp order, so the newest edit wins on every device.
- **The sync key is the account.** Every device holding the same key shares a
  store (Sync tab: copy on one device, paste on another).

## Extending

- New kind of change → add an event to `src/domain/TaskEvents.ts` and a case
  to `TaskBook.applyInPlace`. Events are stored forever: add new ones or
  optional fields, never change what an existing one means.
- New place for tasks (e.g. "Waiting on someone") → add a case to `Placement`.
- New view → a query in `TaskBook.ts` plus a component. The UI never writes
  state directly; it calls `TaskStore` through the atoms in `src/ui/atoms.ts`.
