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
