# WhatDo command shorthands.
# More recipes (run-server, db, test) are added as those modules land.

# Show available recipes.
default:
    @just --list

# Generate the Tuist-managed Xcode workspace.
generate:
    tuist generate --no-open

# Build the macOS app target.
build:
    tuist build WhatDo

# Build and run the macOS app.
run-app:
    tuist run WhatDo

# Remove generated Tuist artifacts.
clean:
    tuist clean
    trash *.xcodeproj *.xcworkspace 2>/dev/null || true
