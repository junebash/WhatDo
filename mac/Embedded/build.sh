#!/usr/bin/env bash
# Builds WhatDoCore with Embedded Swift for Wasm: WhatDoWeb into src/core/whatdo-core.wasm, the module the web app
# loads, with a hash of its sources beside it (stamp.mjs), and Probe, which check.mjs runs with the shared vectors.
# The module isn't byte-for-byte reproducible across checkouts: a few bytes of Swift metadata depend on where it's
# built. Prints the web module's size.
# Needs Swift 6.4.3 with its Wasm SDK and binaryen's wasm-opt (setup.sh installs them) and Node.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[ -f ~/.local/share/swiftly/env.sh ] && . ~/.local/share/swiftly/env.sh
[ -d "$here/.tools/binaryen/bin" ] && PATH="$here/.tools/binaryen/bin:$PATH"
cd "$here"
swift build -c release --swift-sdk swift-6.4.3-RELEASE_wasm-embedded -Xswiftc -Osize
optimize() {
  wasm-opt -Oz --strip-debug --strip-producers --enable-bulk-memory --enable-sign-ext --enable-mutable-globals \
    --enable-nontrapping-float-to-int "$1" -o "$2"
}
optimize .build/release/Probe.wasm .build/WhatDoCore.wasm
node check.mjs .build/WhatDoCore.wasm
web="$here/../../src/core/whatdo-core.wasm"
optimize .build/release/WhatDoWeb.wasm "$web"
printf 'whatdo-core.wasm: raw %d, gzip %d\n' "$(wc -c <"$web")" "$(gzip -9c "$web" | wc -c)"
node stamp.mjs >"$web.sources"
