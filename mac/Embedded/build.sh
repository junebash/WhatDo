#!/usr/bin/env bash
# Builds WhatDoCore with Embedded Swift for Wasm, checks it and the shared vectors with check.mjs, and prints its size,
# which counts the vector checks too: about 50 KB brotli of JSON parsing and number printing the core doesn't need.
# Needs Swift 6.4.3 with its Wasm SDK (see spike/swift-wasm/README.md), binaryen, brotli and Node.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[ -f ~/.local/share/swiftly/env.sh ] && . ~/.local/share/swiftly/env.sh
cd "$here"
swift build -c release --swift-sdk swift-6.4.3-RELEASE_wasm-embedded -Xswiftc -Osize
wasm=.build/WhatDoCore.wasm
wasm-opt -Oz --strip-debug --strip-producers --enable-bulk-memory --enable-sign-ext --enable-mutable-globals \
  --enable-nontrapping-float-to-int .build/release/Probe.wasm -o "$wasm"
node check.mjs "$wasm"
printf 'size: raw %d, gzip %d, brotli %d\n' "$(wc -c <"$wasm")" "$(gzip -9c "$wasm" | wc -c)" \
  "$(brotli -c -q 9 "$wasm" | wc -c)"
