# WhatDo

WhatDo is a daily task planner for [Mac and iPhone](swift/README.md). Both apps save changes
locally and sync through the same Swift server. The web app has retired. The server still
opens a browser for GitHub sign-in and OAuth consent.

Before switching an installation over, bring any offline web clients online and confirm their
last edits reached a native device. The server unregisters the old service worker on its next
successful update. It doesn't clear browser storage or force open tabs to reload.

## Running the server

`swift/Server` runs Hummingbird and stores the journal and account in a single SQLite file.
Build and test from the repository root with Swift and the SQLite development headers:

```sh
swift test --package-path swift/Server
swift build --package-path swift/Server -c release --product whatdo-server
HOST=127.0.0.1 swift/Server/.build/release/whatdo-server
```

`HOST` defaults to `0.0.0.0`, `PORT` to `3000` and `DB_SWIFT` to `whatdo-swift.db`.
Without `WHATDO_ACCOUNT_USER`, anyone who can reach `/api/v1/sync` can sync. Keep that
configuration private. Native clients need an account and use OAuth at `/api/v1/device-sync`.
Check `/api/v1/hello` directly on loopback for the protocol version. The root returns 410.

## Production

`deploy/start.sh` runs the Swift server on loopback behind oauth2-proxy. Never expose the
server directly: it trusts the proxy's `X-Forwarded-User` for consent and account management.
The proxy admits one GitHub login. Configure:

- `WHATDO_ACCOUNT_USER`: the admitted GitHub login.
- `TZ`: the time zone MCP uses for today.
- `OAUTH2_PROXY_CLIENT_ID` and `OAUTH2_PROXY_CLIENT_SECRET`: credentials for a GitHub OAuth app.
- `OAUTH2_PROXY_REDIRECT_URL`: its callback, `https://<your-server>/oauth2/callback`.
- `OAUTH2_PROXY_COOKIE_SECRET`: 32 random bytes, URL-safe base64 encoded.
- `PORT` (public, default `8080`), `APP_PORT` (loopback, default `3001`) and `DB_SWIFT`.

The Docker image expects a persistent volume at `/data`. The proxy exposes `/ready` and `/ping`.

### Deploying to an Amp box

`deploy/box-build.sh` builds the server and packages SQLite and oauth2-proxy in `bin/`.
`deploy/box-start.sh` uses the deployment's port, persistent data directory and callback URL.
The private deployment repository supplies `.amp/box.yaml`. For a standalone checkout use:

```yaml
build: bash deploy/box-build.sh
source: false
artifacts: [bin, deploy]
services:
  web:
    command: bash deploy/box-start.sh
    env:
      WHATDO_ACCOUNT_USER: <your GitHub login>
      TZ: <your time zone>
```

Set the `OAUTH2_PROXY_*` values except the redirect URL as deployment secrets.

### Backing up

Run `DB_SWIFT=<data dir>/whatdo-swift.db bash deploy/backup.sh <dir>` in the release.
It takes a consistent copy, exports the journal and book, starts a server on a scratch
copy and verifies that the restored exports match. `whatdo-server import` loads a journal
into an empty database.

## MCP

Add `https://<your-server>/mcp` to an MCP client, sign in with GitHub and choose Allow.
The server accepts HTTPS, loopback HTTP and native reverse-domain redirects such as
`com.junebash.whatdo:/oauth`. MCP uses the same event log as the native clients.

- Read tasks and open projects with `list_tasks`. Create, rename and schedule tasks with
  `add_task`, `rename_task` and `move_task`.
- Set details with `set_task_context`, `set_task_project` and `set_task_notes`.
- Manage projects with `create_project`, `close_project` and `make_next_action`.
- Check routines with `list_routines` and record or undo completions with `log_routine`.

Access tokens last an hour. Refresh tokens rotate on use and lapse after 90 days unused.
Clients can revoke their grants at `/revoke`. The authenticated account can list grants
with `GET /connected-apps` and disconnect one with `DELETE /connected-apps/:id`.

## Shared Swift core

`WhatDoCore` derives tasks, projects and routines from events. `WhatDoWire` encodes them
as JSON. `WhatDoSync` applies local edits immediately and resumes from the last server
sequence number after reconnecting. Concurrent edits replay in timestamp order.

Events stay in the journal indefinitely. Preserve existing meanings and use optional fields
for new placements so older devices can still decode the journal. Cover changes with
[test vectors](vectors/README.md) and run the native tests as well as the server suite.
