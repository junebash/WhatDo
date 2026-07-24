# WhatDo command shorthands.

# The Postgres host port this checkout's `docker compose` container publishes
# on (DO-115). docker-compose.yml's `postgres` service already gets a
# distinct *Compose project* per checkout for free — Compose defaults the
# project name to the containing directory's basename, which differs between
# the primary checkout and every `git worktree` beside it — but a host-port
# bind is global to the machine, not scoped to a project, so two checkouts
# both defaulting to Postgres's own 5432 would still collide the instant both
# ran `just db-up`/`verify-slice` at once. Hashing `pwd` gives each checkout a
# stable, coordination-free default port instead. Collisions across two
# checkouts are possible in principle (a 1-in-1000 chance per pair) but not
# worth guarding further for the handful of worktrees one machine runs
# concurrently — override `WHATDO_DB_PORT` explicitly if one ever lands.
_db_port := `p=$(pwd | cksum | cut -d' ' -f1); echo $(( 15432 + p % 1000 ))`
export WHATDO_DB_PORT := env_var_or_default("WHATDO_DB_PORT", _db_port)

# Connection string for the local Postgres instance (matches
# docker-compose.yml). The port is this checkout's derived `WHATDO_DB_PORT`
# above, not Postgres's default 5432 — `just db-up` echoes the resolved value.
export DATABASE_URL := env_var_or_default(
    "DATABASE_URL", "postgres://whatdo:whatdo@localhost:" + WHATDO_DB_PORT + "/whatdo"
)

# Show available recipes.
default:
    @just --list

# Generate the Tuist-managed Xcode workspace.
generate:
    tuist generate --no-open

# "Everything" means every SPM target (shared, client, and server modules)
# plus the macOS app — the same pair of commands the old bare `build` ran.
# Build the macOS app, the server, or (default) everything.
build target="both":
    #!/usr/bin/env bash
    set -euo pipefail
    case "{{target}}" in
      app) tuist build WhatDo ;;
      server) swift build --product server ;;
      both) swift build; tuist build WhatDo ;;
      *) echo "error: unknown build target '{{target}}' — expected app, server, or both." >&2; exit 1 ;;
    esac

# Run the full SPM test suite.
test:
    swift test

# Run the opt-in Postgres suite (ServerDatabaseTests' `.serialized` "Postgres"
# suite) against Postgres, gated on WHATDO_POSTGRES_TESTS. Bare `swift test
# --filter Postgres` run outside `just` doesn't have this: this checkout's
# DATABASE_URL (derived port, DO-115) is only exported into processes `just`
# launches — see the `export` lines above, the same mechanism `db-migrate`
# already relies on — so a bare invocation silently falls back to
# PostgresDatabase.swift's hardcoded 5432 default, which this checkout's
# container doesn't bind. Expects `just db-up && just db-migrate` first.
test-postgres:
    WHATDO_POSTGRES_TESTS=1 swift test --filter Postgres

# Drive the §8.11 acceptance loop end-to-end: reset Postgres, boot the server,
# and run the live-server integration suite (create → sync → persist/reload →
# urgency-sorted). Self-contained — starts and stops its own server.
#
# `reset` selects which recipe provisions a clean Postgres. Defaults to the
# Docker-based `db-reset` for local dev. CI (DO-103) passes `db-reset-remote`
# instead, since GitHub's macOS runners have no Docker — see that recipe.
verify-slice reset="db-reset":
    #!/usr/bin/env bash
    set -euo pipefail
    just {{reset}}
    swift build --product server
    # Fail fast if port 8080 is already held (e.g. a server left running from a
    # prior `verify-slice`/`run-server` whose shutdown didn't fire). Without
    # this check the freshly-built server below fails to bind, the poll loop
    # still finds *something* answering on the port, and the suite silently
    # runs against that stale binary instead — passing or failing based on
    # whatever code it was built from, not this checkout's (DO-86).
    if lsof -nP -iTCP:8080 -sTCP:LISTEN >/dev/null 2>&1; then
      echo "error: port 8080 is already in use — verify-slice needs it free to boot its own server." >&2
      echo "  Find and stop the process, e.g.: lsof -nP -iTCP:8080 -sTCP:LISTEN" >&2
      exit 1
    fi
    .build/debug/server &
    SERVER_PID=$!
    trap "kill ${SERVER_PID} 2>/dev/null || true" EXIT
    for _ in $(seq 1 30); do
      # `kill -0` confirms *our* server process is still alive, not just that
      # something answers on the port — a plain curl-only poll can't tell our
      # server apart from a stale one that won the bind race.
      if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
        echo "error: the server process exited before becoming ready (see build/bind errors above)." >&2
        exit 1
      fi
      if curl -sf -o /dev/null -X POST http://127.0.0.1:8080/sync/pull \
        -H 'Content-Type: application/json' -d '{"cursor":{}}'; then break; fi
      sleep 1
    done
    WHATDO_INTEGRATION_SERVER="http://127.0.0.1:8080" swift test --filter IntegrationTests
    echo "Inspect the server state with:"
    echo "  docker compose exec postgres psql -U whatdo -d whatdo -c 'SELECT sequence, entity_kind FROM mutation_log ORDER BY sequence;' -c 'SELECT title, priority FROM actions;'"

# Drive the DO-91 multi-writer spike: build the CLI, launch two writer
# processes concurrently against a fresh on-disk store under the stock GRDB
# config, verify the result, then repeat under the hardened (busy_timeout)
# config. The stock round is an observation — a SQLITE_BUSY failure there is
# the expected finding and does not abort the recipe — but the hardened round
# must come out clean, or the recipe fails loudly.
spike-multi-writer:
    #!/usr/bin/env bash
    # Not `set -e`: the stock round's writers are *expected* to exit nonzero,
    # and their exit codes must be captured via `wait`, not aborted on.
    # Every fallible step below is therefore checked explicitly instead.
    set -uo pipefail
    if ! swift build --product multiwriterspike; then
      echo "FAIL: swift build --product multiwriterspike failed." >&2
      exit 1
    fi
    bin=.build/debug/multiwriterspike
    iterations=50

    # Every store `run_round` creates is registered here and swept up on any
    # exit — normal completion, an early `exit 1`, or Ctrl-C — so a failure
    # partway through never leaks a temp store (or its -wal/-shm siblings).
    # Precedent: `verify-slice`'s EXIT trap for its background server.
    stores=()
    cleanup() {
      for store in "${stores[@]:-}"; do
        rm -f "${store}" "${store}-wal" "${store}-shm"
      done
    }
    trap cleanup EXIT

    run_round() {
      local config="$1" a_rc_var="$2" b_rc_var="$3" verify_rc_var="$4"
      local store
      store="$(mktemp "${TMPDIR:-/tmp}/whatdo-multiwriter-${config}-XXXXXX")"
      local mktemp_rc=$?
      if [ "${mktemp_rc}" -ne 0 ] || [ -z "${store}" ]; then
        echo "FAIL: mktemp failed for the ${config} store." >&2
        exit 1
      fi
      stores+=("${store}")
      echo "=== ${config} config: store=${store} ==="
      # Initialize the store (migrate + convert to WAL) from a single process
      # first. Two processes racing to create *and* WAL-convert the same
      # brand-new file is its own (uninteresting) race, distinct from the
      # steady-state cross-process append contention this spike measures — a
      # second writer joining an *existing* store (the P15 scenario) never
      # hits it.
      "${bin}" writer --path "${store}" --label warmup --iterations 0 --config "${config}"
      if [ $? -ne 0 ]; then
        echo "FAIL: warm-up init of the ${config} store itself failed." >&2
        exit 1
      fi
      # writerA/writerB are launched back-to-back with no barrier between
      # them, so a "clean" round is not proof the writes actually overlapped
      # in time — only that if they did, nothing broke. In practice `&`
      # launches them close enough together (and 50 iterations each takes
      # long enough) that the stock round's failures below show the overlap
      # reliably does happen.
      "${bin}" writer --path "${store}" --label writerA --iterations "${iterations}" \
        --config "${config}" &
      local pid_a=$!
      "${bin}" writer --path "${store}" --label writerB --iterations "${iterations}" \
        --config "${config}" &
      local pid_b=$!
      wait "${pid_a}"; local rc_a=$?
      wait "${pid_b}"; local rc_b=$?
      echo "${config}: writerA exit=${rc_a} writerB exit=${rc_b}"
      "${bin}" verify --path "${store}" \
        --expect "writerA=${iterations}" --expect "writerB=${iterations}"
      local rc_verify=$?
      printf -v "${a_rc_var}" '%s' "${rc_a}"
      printf -v "${b_rc_var}" '%s' "${rc_b}"
      printf -v "${verify_rc_var}" '%s' "${rc_verify}"
    }

    echo "--- Stock GRDB config (observation only) ---"
    run_round stock stock_a stock_b stock_verify

    echo
    echo "--- Hardened config (busy_timeout) — must come out clean ---"
    run_round hardened hardened_a hardened_b hardened_verify

    echo
    echo "=== DO-91 spike summary ==="
    echo "stock:    writerA exit=${stock_a} writerB exit=${stock_b} verify exit=${stock_verify}"
    echo "hardened: writerA exit=${hardened_a} writerB exit=${hardened_b} verify exit=${hardened_verify}"

    if [ "${hardened_a}" -ne 0 ] || [ "${hardened_b}" -ne 0 ] || [ "${hardened_verify}" -ne 0 ]; then
      echo "FAIL: hardened config was not clean — see output above." >&2
      exit 1
    fi
    echo "PASS: hardened config survived concurrent writers cleanly."

# `both` boots Postgres and the server in the background, launches the app
# against them, and tears the server back down when the app exits.
# `run server`/`run both` bring Postgres up themselves (`db-up` is idempotent),
# so a bare `just run both` from a cold machine is the whole live stack. The
# port-8080 guard and readiness poll mirror `verify-slice`'s, and for the same
# DO-86 reason: without them a stale server from an earlier run silently wins
# the bind and the app talks to whatever code *that* binary was built from.
# Run the macOS app (default), the server, or both.
run target="app":
    #!/usr/bin/env bash
    set -euo pipefail
    case "{{target}}" in
      app) tuist run WhatDo ;;
      server)
        just db-up
        swift run server
        ;;
      both)
        just db-up
        swift build --product server
        if lsof -nP -iTCP:8080 -sTCP:LISTEN >/dev/null 2>&1; then
          echo "error: port 8080 is already in use — 'run both' needs it free to boot its own server." >&2
          echo "  Find and stop the process, e.g.: lsof -nP -iTCP:8080 -sTCP:LISTEN" >&2
          exit 1
        fi
        .build/debug/server &
        SERVER_PID=$!
        trap "kill ${SERVER_PID} 2>/dev/null || true" EXIT
        for _ in $(seq 1 30); do
          if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
            echo "error: the server process exited before becoming ready (see errors above)." >&2
            exit 1
          fi
          if curl -sf -o /dev/null -X POST http://127.0.0.1:8080/sync/pull \
            -H 'Content-Type: application/json' -d '{"cursor":{}}'; then break; fi
          sleep 1
        done
        tuist run WhatDo
        ;;
      *) echo "error: unknown run target '{{target}}' — expected app, server, or both." >&2; exit 1 ;;
    esac

# Build and run the iOS app on a simulator (DO-16). Tuist picks a
# booted/available destination automatically, matching `run`'s macOS recipe;
# pass an explicit simulator via `tuist run WhatDo-iOS --device "<name>"`
# directly if a specific one is needed.
run-ios:
    tuist run WhatDo-iOS

# Start local Postgres via Docker Compose and wait until it's reachable.
db-up:
    docker compose up -d --wait
    @echo "Postgres is up. DATABASE_URL={{DATABASE_URL}}"

# Stop local Postgres (containers removed, volume kept).
db-down:
    docker compose down

# Apply pending database migrations to the local Postgres instance.
db-migrate:
    swift run server migrate

# Drop and recreate the local Postgres database (volume included), then re-apply migrations.
db-reset:
    docker compose down --volumes
    just db-up
    just db-migrate

# Drop and recreate the database named in DATABASE_URL against an
# already-reachable Postgres server, then re-apply migrations — the same end
# state as `db-reset`, without Docker's container lifecycle. For
# environments where Postgres is already running some other way (a Homebrew
# service, a managed instance, ...) — notably GitHub Actions' macOS runners,
# which have no Docker at all (see .github/workflows/ci.yml). Connects to
# the sibling `postgres` maintenance database to do the drop/create, since a
# database can't drop itself; assumes DATABASE_URL has no trailing slash or
# query string, which holds for every DATABASE_URL this repo produces (see
# the `export` above).
db-reset-remote:
    #!/usr/bin/env bash
    set -euo pipefail
    admin_url="${DATABASE_URL%/*}/postgres"
    db_name="${DATABASE_URL##*/}"
    psql "${admin_url}" -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS \"${db_name}\";"
    psql "${admin_url}" -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${db_name}\";"
    just db-migrate

# Check formatting without modifying files.
lint:
    swift-format lint --recursive --strict Sources Tests Package.swift

# Format all Swift sources in place.
format:
    swift-format format --recursive --in-place Sources Tests Package.swift

# Remove build artifacts and generated Tuist project files.
clean:
    tuist clean
    swift package clean
    trash .build *.xcodeproj *.xcworkspace Derived 2>/dev/null || true
