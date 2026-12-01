#!/bin/sh
# Xcode Cloud runs this after cloning. The repo has no Xcode project, so generate one with Tuist, at the version
# swift/mise.toml pins.
set -eu

curl -fsSL https://mise.run | sh
export PATH="$HOME/.local/bin:$PATH"

cd "$(dirname "$0")/.."
mise trust --yes mise.toml
mise install
mise exec -- tuist install
mise exec -- tuist generate --no-open
