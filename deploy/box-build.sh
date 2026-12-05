#!/bin/bash
# Builds the release for an Amp box (see "Deploying to an Amp box" in the README). Apps can't install software
# on a box, so the server (swift/Server), the SQLite library it links and oauth2-proxy ship in the release's bin/.
set -euo pipefail
OAUTH2_PROXY_VERSION=7.15.4

npm ci
npm run build

rm -rf bin && mkdir -p bin/lib
curl -fsSL "https://github.com/oauth2-proxy/oauth2-proxy/releases/download/v$OAUTH2_PROXY_VERSION/oauth2-proxy-v$OAUTH2_PROXY_VERSION.linux-amd64.tar.gz" \
  | tar -xz -C bin --strip-components=1 "oauth2-proxy-v$OAUTH2_PROXY_VERSION.linux-amd64/oauth2-proxy"
bin/oauth2-proxy --version >/dev/null

# The Swift runtime is linked in; SQLite, which GRDB links from the system, ships in bin/lib.
if [ ! -f ~/.local/share/swiftly/env.sh ]; then
  tmp=$(mktemp -d)
  curl -fsSL "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz" | tar -xz -C "$tmp"
  "$tmp/swiftly" init --quiet-shell-followup --assume-yes --skip-install
  rm -rf "$tmp"
fi
. ~/.local/share/swiftly/env.sh
swift --version 2>/dev/null | grep -q 'Swift version 6.4.3 ' || swiftly install 6.4.3 --use --assume-yes
(cd swift/Server && swift build -c release --static-swift-stdlib --product whatdo-server)
cp swift/Server/.build/release/whatdo-server bin/
cp -L "$(ldd bin/whatdo-server | awk '/libsqlite3/ {print $3; exit}')" bin/lib/libsqlite3.so.0
if LD_LIBRARY_PATH=bin/lib ldd bin/whatdo-server | grep 'not found'; then
  echo "whatdo-server is missing a library" >&2
  exit 1
fi
