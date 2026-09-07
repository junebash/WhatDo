# Private Fly deployment

WhatDo uses the same GitHub username restriction as Homebody: only `junebash`.
OAuth2 Proxy is the only public listener, serves the built PWA, and strips `/api`
before forwarding requests to Swift on `127.0.0.1:3001`. Anonymous API requests
return 401. The app has one shared dataset; adding users to the gateway would
give them access to that dataset, not separate accounts.

## First deployment

1. Create `junebash-whatdo` in the personal Fly organization, region `sjc`.
   This app and `junebash-whatdo-db` have been provisioned. The database uses
   one shared CPU, 512 MB RAM, Postgres 18.1, and an encrypted 1 GB volume.
2. Provision Postgres on Fly's private network and attach it to this app, setting
   its `DATABASE_URL` secret. Use `--superuser=false` when attaching; the app
   needs only ownership of its own database. The backend currently disables database TLS; use
   only the encrypted Fly private network or a loopback database connection.
   Do not use a public database endpoint with this configuration.
3. Register a separate [GitHub OAuth app](https://github.com/settings/applications/new):
   - Name: `WhatDo`
   - Homepage: `https://junebash-whatdo.fly.dev`
   - Callback: `https://junebash-whatdo.fly.dev/oauth2/callback`
4. Run `python3 deploy/configure-secrets.py` locally. It prompts for the client ID
   and hidden client secret, generates a cookie secret, and stages them in Fly.
   Do not paste credentials into chat or commit them.
5. Run `fly deploy --ha=false`. Schema migrations run before the API starts.
6. Sign in and verify capture, sync, reload, and a second browser/device.

The proxy requests `user:email read:org` because GitHub session enrichment reads
email, organization, and team membership even with a username allowlist.
The pinned proxy's [structured configuration](https://oauth2-proxy.github.io/oauth2-proxy/configuration/alpha-config/)
provides the API path rewrite without another server.

## Building away from Fly

The runtime app never compiles Swift, and local Docker builds are not part of
the deployment workflow. `.github/workflows/fly.yml` builds Swift directly on an
Ubuntu runner using `swift build`, caches `.build`, and builds the frontend with
npm. Its `ci-production` image target only packages those finished artifacts.
It uploads the image to Fly and uses `fly deploy --image` to run it.

The workflow runs after successful CI on `main`, or manually from GitHub Actions.
It requires a GitHub Actions secret named `FLY_API_TOKEN`, scoped to deployments
of `junebash-whatdo`. OAuth and database credentials stay in Fly runtime secrets.
CI also tests the packaged GitHub gateway against disposable Postgres before
deploying. Image layers use [Docker's GitHub Actions cache](https://docs.docker.com/build/ci/github-actions/cache/).

The `production` target remains available for a remote Fly build as a fallback:
`fly deploy --remote-only --ha=false`. It compiles on a separate temporary Fly
builder, never on the small app machine.

## Verification

```sh
fly config validate
docker build --target auth-test -t whatdo-auth:test .
docker network create whatdo-auth-test
docker run -d --name whatdo-auth-db --network whatdo-auth-test \
  -e POSTGRES_USER=whatdo -e POSTGRES_PASSWORD=local-test-only \
  -e POSTGRES_DB=whatdo postgres:18.1
docker run --rm --network whatdo-auth-test \
  -e DATABASE_URL=postgres://whatdo:local-test-only@whatdo-auth-db:5432/whatdo \
  whatdo-auth:test
```

Run these against disposable test containers only. The auth test replaces GitHub
with a local provider and verifies anonymous assets/API, forged headers, denied
users, owner login, push/pull routing, restart, and cookie tampering. The image
build also runs the backend route tests. Real GitHub authorization still needs
to be checked after registering the OAuth app.

## Storage and recovery

Postgres holds server history. Keep persistent volumes and scheduled snapshots;
take a logical `pg_dump` before migrations and occasionally verify restoration
into a separate database. A small single-node database is a personal deployment
tradeoff: it has downtime during failures and is not highly available. Fly's
[unmanaged Postgres](https://fly.io/docs/postgres/getting-started/what-you-should-know/)
requires you to manage backups, recovery, and upgrades.

The web machine can stop when idle; the database is separate. Do not destroy the
database or its volume when redeploying the web app. Storage outages return 503
so pending browser edits remain available for retry.

Browser data is tied to its origin. Existing data on localhost or an earlier
host does not automatically appear at the Fly URL. Export it before changing
origins. The current UI exports backups but does not provide an import flow;
plan a transfer before relying on the new origin if you have existing data.

GitHub logout ends the network session, but this offline-first PWA retains its
cached shell and IndexedDB on that device. Use a trusted browser profile; clear
site data only after syncing or exporting pending changes. After a session
expires, use the app's “Sign in with GitHub” link (or visit
`/oauth2/start?rd=%2F`) to sign in again.
