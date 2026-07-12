# WhatDo command shorthands.

# Connection string for the local Postgres instance (matches docker-compose.yml).
export DATABASE_URL := env_var_or_default("DATABASE_URL", "postgres://whatdo:whatdo@localhost:5432/whatdo")

# Show available recipes.
default:
    @just --list

# Generate the Tuist-managed Xcode workspace.
generate:
    tuist generate --no-open

# Build every SPM target (shared, client, and server modules) plus the app.
build:
    swift build
    tuist build WhatDo

# Run the full SPM test suite.
test:
    swift test

# Drive the §8.11 acceptance loop end-to-end: reset Postgres, boot the server,
# and run the live-server integration suite (create → sync → persist/reload →
# urgency-sorted). Self-contained — starts and stops its own server.
verify-slice:
    #!/usr/bin/env bash
    set -euo pipefail
    just db-reset
    swift build --product server
    .build/debug/server &
    SERVER_PID=$!
    trap "kill ${SERVER_PID} 2>/dev/null || true" EXIT
    for _ in $(seq 1 30); do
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

# Build and run the `server` executable locally (expects `just db-up` first).
run-server:
    swift run server

# Build and run the macOS app.
run-app:
    tuist run WhatDo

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
