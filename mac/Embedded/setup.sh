#!/usr/bin/env bash
# Installs what build.sh needs on Linux x86_64: Swift 6.4.3 through swiftly, its Wasm SDK, and binaryen pinned into
# .tools/. Safe to run again.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
if [ ! -f ~/.local/share/swiftly/env.sh ]; then
  tmp="$(mktemp -d)"
  curl -fsSL "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz" | tar -xz -C "$tmp"
  "$tmp/swiftly" init --quiet-shell-followup --assume-yes --skip-install
fi
. ~/.local/share/swiftly/env.sh
swift --version 2>/dev/null | grep -q 'Swift version 6.4.3 ' || swiftly install 6.4.3 --use --assume-yes
hash -r
swift sdk list | grep -q '^swift-6.4.3-RELEASE_wasm$' || swift sdk install \
  https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz \
  --checksum 5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12
if [ ! -x "$here/.tools/binaryen/bin/wasm-opt" ]; then
  mkdir -p "$here/.tools/binaryen"
  curl -fsSL https://github.com/WebAssembly/binaryen/releases/download/version_120/binaryen-version_120-x86_64-linux.tar.gz \
    | tar -xz -C "$here/.tools/binaryen" --strip-components=1
fi
