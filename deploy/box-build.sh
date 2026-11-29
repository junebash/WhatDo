#!/bin/bash
# Builds the release for an Amp box (see "Deploying to an Amp box" in the README). Apps can't install software
# on a box, so bun and oauth2-proxy ship in the release's bin/, pinned like the Dockerfile's.
set -euo pipefail
BUN_VERSION=1.4.4
OAUTH2_PROXY_VERSION=7.15.4

npm ci
npm run build
npm prune --omit=dev

rm -rf bin && mkdir bin
tmp=$(mktemp -d)
curl -fsSL -o "$tmp/bun.zip" "https://github.com/oven-sh/bun/releases/download/bun-v$BUN_VERSION/bun-linux-x64.zip"
unzip -jq "$tmp/bun.zip" bun-linux-x64/bun -d bin
curl -fsSL "https://github.com/oauth2-proxy/oauth2-proxy/releases/download/v$OAUTH2_PROXY_VERSION/oauth2-proxy-v$OAUTH2_PROXY_VERSION.linux-amd64.tar.gz" \
  | tar -xz -C bin --strip-components=1 "oauth2-proxy-v$OAUTH2_PROXY_VERSION.linux-amd64/oauth2-proxy"
rm -rf "$tmp"
bin/bun --version >/dev/null
bin/oauth2-proxy --version >/dev/null
