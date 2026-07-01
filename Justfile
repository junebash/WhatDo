# WhatDo command shorthands.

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

# Start local Postgres via Docker Compose.
db-up:
    docker compose up -d

# Stop local Postgres (containers removed, volume kept).
db-down:
    docker compose down

# Apply pending database migrations to the local Postgres instance.
db-migrate:
    swift run server migrate

# Drop and recreate the local Postgres database, then re-apply migrations.
db-reset: db-down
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
