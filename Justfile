# Linux-first WhatDo development commands.

_db_port := `p=$(pwd | cksum | cut -d' ' -f1); echo $(( 15432 + p % 1000 ))`
export WHATDO_DB_PORT := env_var_or_default("WHATDO_DB_PORT", _db_port)
export DATABASE_URL := env_var_or_default(
    "DATABASE_URL", "postgres://whatdo:whatdo@localhost:" + WHATDO_DB_PORT + "/whatdo"
)

default:
    @just --list

# Build the PWA and retained Swift backend.
build:
    npm --prefix typescript run build
    swift build --product server

# Run all tests that do not need a live Postgres server or browser.
test:
    npm --prefix typescript test
    swift test

# Run formatting, static checks, unit tests, and production builds.
check:
    npm --prefix typescript run check
    swift-format lint --recursive --strict Sources Tests Package.swift
    swift test
    swift build --product server

# Run Postgres parity, live protocol, and production-browser workflows.
verify-live reset="db-reset":
    #!/usr/bin/env bash
    set -euo pipefail
    just {{reset}}
    npm --prefix typescript run build
    swift build --product server
    for port in 8080 4173; do
      if lsof -nP -iTCP:"${port}" -sTCP:LISTEN >/dev/null 2>&1; then
        echo "error: verify-live needs port ${port} free" >&2
        exit 1
      fi
    done
    .build/debug/server > /tmp/whatdo-server.log 2>&1 &
    server_pid=$!
    API_BASE_URL=http://127.0.0.1:8080 \
      typescript/node_modules/.bin/vite preview typescript/apps/web \
      --host 127.0.0.1 --port 4173 \
      > /tmp/whatdo-web.log 2>&1 &
    web_pid=$!
    trap 'kill ${server_pid} 2>/dev/null || true; kill ${web_pid} 2>/dev/null || true' EXIT
    for url in http://127.0.0.1:8080/health http://127.0.0.1:4173/; do
      for _ in $(seq 1 60); do
        if curl -fsS -o /dev/null "${url}"; then break; fi
        sleep 1
      done
      curl -fsS -o /dev/null "${url}"
    done
    WHATDO_POSTGRES_TESTS=1 swift test --filter Postgres
    WHATDO_INTEGRATION_SERVER=http://127.0.0.1:8080 npm --prefix typescript test
    WHATDO_WEB_URL=http://127.0.0.1:4173 \
      npm --prefix typescript run test:e2e --workspace @whatdo/web

# Start the PWA development stack in an Amp Orb. Elsewhere, start Postgres and
# run `just run-server` plus `npm --prefix typescript run dev --workspace @whatdo/web`.
run-server:
    just db-up
    swift run server

db-up:
    docker compose up -d --wait
    @echo "Postgres is up. DATABASE_URL={{DATABASE_URL}}"

db-down:
    docker compose down

db-migrate:
    swift run server migrate

db-reset:
    docker compose down --volumes
    just db-up
    just db-migrate

# Reset an already-running Postgres instance, used by Linux CI services.
db-reset-remote:
    #!/usr/bin/env bash
    set -euo pipefail
    admin_url="${DATABASE_URL%/*}/postgres"
    db_name="${DATABASE_URL##*/}"
    psql "${admin_url}" -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS \"${db_name}\";"
    psql "${admin_url}" -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${db_name}\";"
    just db-migrate

format:
    swift-format format --recursive --in-place Sources Tests Package.swift

clean:
    swift package clean
    rm -rf typescript/apps/web/dist typescript/apps/web/test-results \
      typescript/apps/web/playwright-report
