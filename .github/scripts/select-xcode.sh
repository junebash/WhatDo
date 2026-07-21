#!/usr/bin/env bash
# Selects, via `xcode-select`, whichever Xcode installed on this runner ships
# a Swift 6.2.x toolchain — matching the repo's pin (.tool-versions: "swift
# 6.2.4") at minor-version granularity.
#
# Why not just hardcode an Xcode version/path? GitHub's macOS runner images
# preinstall a rotating set of recent Xcode builds and periodically retire
# older ones (see actions/runner-images); which specific build ships Swift
# 6.2.4 exactly (vs. 6.2.1, 6.2.3, ...) drifts over time and isn't
# guaranteed to remain resident. Matching on the Swift minor version instead
# of a specific Xcode build/path keeps this script working across that
# churn. A minor-version mismatch (no 6.2.x present at all) is judged a real
# problem worth failing loudly for, rather than silently building against
# whatever Xcode happens to be selected by default.
set -euo pipefail
shopt -s nullglob

pinned_minor="6.2"
selected=""

# Newest first, so if more than one Xcode ships a 6.2.x toolchain we land on
# the latest (closest) patch to the local 6.2.4 pin.
#
# `mapfile`/`readarray` (bash 4+) isn't available here: macOS ships bash
# 3.2 as /bin/bash (frozen pre-GPLv3) and GitHub's macOS runners follow
# suit, so `#!/usr/bin/env bash` resolves to 3.2 unless something else on
# PATH shadows it. The `while read` + process-substitution loop below is
# the bash-3.2-portable equivalent.
#
# `xcodes` (not `candidates` directly) is the nullglob-expanded array: with
# no /Applications/Xcode_*.app match, nullglob collapses the glob to zero
# words, so `xcodes` is genuinely empty and `${#xcodes[@]}` is a reliable 0
# check. Feeding the bare glob straight into `printf '%s\n' … | while read`
# instead would still emit one blank line even with zero matches (`printf`
# with a %s conversion and no argument prints one empty conversion), which
# would make `candidates` spuriously non-empty and swallow the "no Xcode
# installed at all" diagnostic below.
candidates=()
xcodes=(/Applications/Xcode_*.app)
if [ "${#xcodes[@]}" -gt 0 ]; then
  while IFS= read -r xcode; do
    candidates+=("${xcode}")
  done < <(printf '%s\n' "${xcodes[@]}" | sort -rV)
fi
for xcode in "${candidates[@]}"; do
  # `swift -version`'s first line is e.g. "swift-driver version: 1.127.15
  # Apple Swift version 6.2.4 (swiftlang-6.2.4.1.4 clang-...)" — the
  # version we want is mid-line, not at the start, so match on "Apple
  # Swift version" rather than anchoring `^`.
  version="$("${xcode}/Contents/Developer/usr/bin/swift" -version 2>/dev/null \
    | sed -n 's/.*Apple Swift version \([0-9]*\.[0-9]*\).*/\1/p')"
  if [ "${version}" = "${pinned_minor}" ]; then
    selected="${xcode}"
    break
  fi
done

if [ -z "${selected}" ]; then
  echo "::error::No installed Xcode on this runner ships a Swift ${pinned_minor}.x toolchain (checked /Applications/Xcode_*.app/Contents/Developer/usr/bin/swift). Available Xcodes:" >&2
  if [ "${#candidates[@]}" -eq 0 ]; then
    echo "  (none found)" >&2
  else
    printf '  %s\n' "${candidates[@]}" >&2
  fi
  echo "This repo (.tool-versions) pins swift 6.2.4 — bump the pin, or this script's \$pinned_minor once the runner image moves past Swift 6.2 entirely." >&2
  exit 1
fi

full_version="$("${selected}/Contents/Developer/usr/bin/swift" -version 2>/dev/null \
  | sed -n 's/.*Apple Swift version \([0-9][0-9.]*\).*/\1/p')"

echo "Selecting ${selected} (Swift ${full_version})"
sudo xcode-select -s "${selected}/Contents/Developer"
swift --version

# Exposed for the workflow's SwiftPM cache key (a `.build` restored under a
# different toolchain than the one selected this run could be stale).
# Falls back to /dev/null so this script also runs standalone outside
# Actions (e.g. for local validation) without erroring on a missing
# GITHUB_OUTPUT.
echo "swift-version=${full_version}" >> "${GITHUB_OUTPUT:-/dev/null}"
