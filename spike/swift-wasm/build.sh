#!/usr/bin/env bash
# Builds the four variants of the spike core into public/spike/*.wasm and prints their sizes.
#   foundation  the Mac's LocalDate.swift verbatim (Calendar, String(format:)), Codable JSON, full Foundation
#   essentials  the same LocalDate importing FoundationEssentials, Codable JSON
#   stdlib      Foundation-free LocalDate, hand JSON, full Swift (non-Embedded) SDK
#   embedded    the same sources in Embedded Swift
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
. ~/.local/share/swiftly/env.sh
version=6.4.3-RELEASE
out="$here/web/public"
mkdir -p "$out"
variants=("${@:-foundation essentials stdlib embedded}")
read -r -a variants <<<"${variants[*]}"

for variant in "${variants[@]}"; do
  dir="$here/.build-variants/$variant"
  rm -rf "$dir/Sources"
  mkdir -p "$dir/Sources/Core"
  src="$dir/Sources/Core"
  ln -s "$here/Sources/Habit.swift" "$here/Sources/Exports.swift" "$src/"
  sdk="swift-${version}_wasm"
  define=""
  case "$variant" in
    foundation)
      ln -s "$repo/swift/Sources/WhatDoCore/LocalDate.swift" "$here/Sources/BoundaryFoundation.swift" "$src/" ;;
    essentials)
      # String(format:) lives in FoundationInternationalization, not Essentials: the one line that has to change.
      sed -e 's/^import Foundation$/import FoundationEssentials/' \
        -e 's|String(format: "%04d-%02d-%02d", year, month, day)|[(year, 4), (month, 2), (day, 2)].map { n, w in String(repeating: "0", count: max(0, w - String(n).count)) + String(n) }.joined(separator: "-")|' \
        "$repo/swift/Sources/WhatDoCore/LocalDate.swift" >"$src/LocalDate.swift"
      ln -s "$here/Sources/BoundaryFoundation.swift" "$src/"
      define='.define("ESSENTIALS")' ;;
    stdlib)
      ln -s "$here/Sources/LocalDatePure.swift" "$here/Sources/BoundaryManual.swift" "$src/" ;;
    embedded)
      ln -s "$here/Sources/LocalDatePure.swift" "$here/Sources/BoundaryManual.swift" "$src/"
      sdk="swift-${version}_wasm-embedded" ;;
  esac
  cat >"$dir/Package.swift" <<EOF
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
  name: "Core",
  targets: [
    .executableTarget(
      name: "Core",
      swiftSettings: [$define],
      linkerSettings: [.unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"])]
    )
  ]
)
EOF
  (cd "$dir" && swift build -c release --swift-sdk "$sdk" -Xswiftc -Osize 2>&1 | grep -v '^\[' | tail -20)
  wasm="$dir/.build/release/Core.wasm"
  cp "$wasm" "$out/$variant.wasm"
  if command -v wasm-opt >/dev/null; then
    wasm-opt -Oz --strip-debug --strip-producers --enable-bulk-memory --enable-sign-ext --enable-mutable-globals \
      --enable-nontrapping-float-to-int "$out/$variant.wasm" -o "$out/$variant.wasm"
  fi
  raw=$(stat -c %s "$out/$variant.wasm")
  gz=$(gzip -9c "$out/$variant.wasm" | wc -c)
  br=$(brotli -c -q 9 "$out/$variant.wasm" 2>/dev/null | wc -c || echo "?")
  printf '%-11s raw %9d  gzip %8d  brotli %8s\n' "$variant" "$raw" "$gz" "$br"
done
