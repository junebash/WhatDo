#!/bin/bash
# Xcode Cloud runs this after each xcodebuild action. After the archive action of a build started by a mac-v* tag, it
# notarizes the Developer ID–signed app and publishes it as that tag's GitHub release: a .dmg and a .zip.
#
# It notarizes here rather than with Xcode Cloud's Notarize post-action, which runs only after this script.
#
# Set in the workflow's Environment, the keys marked secret:
#   GITHUB_TOKEN          a fine-grained token with Contents: read and write on the repository
#   NOTARY_KEY_ID         an App Store Connect API key with the Developer role or higher: its key ID,
#   NOTARY_ISSUER_ID      its issuer ID,
#   NOTARY_KEY_BASE64     and its .p8 file, base64-encoded (base64 -i AuthKey_XXXX.p8)
# Optional: GITHUB_REPOSITORY (default junebash/WhatDo), GITHUB_API_URL (default https://api.github.com).
set -euo pipefail

[ "${CI_XCODEBUILD_ACTION:-}" = archive ] && [ "${CI_XCODEBUILD_EXIT_CODE:-1}" = 0 ] || exit 0
case "${CI_TAG:-}" in
  mac-v*) ;;
  *) echo "Not a mac-v* tag build, so no release."; exit 0 ;;
esac

fail() { echo "error: $*" >&2; exit 1; }
[ -n "${CI_DEVELOPER_ID_SIGNED_APP_PATH:-}" ] || fail "no Developer ID export: set the Archive action's distribution to Developer ID"
for name in GITHUB_TOKEN NOTARY_KEY_ID NOTARY_ISSUER_ID NOTARY_KEY_BASE64; do
  [ -n "${!name:-}" ] || fail "set $name in the workflow's Environment"
done
repo=${GITHUB_REPOSITORY:-junebash/WhatDo}
api=${GITHUB_API_URL:-https://api.github.com}

app=$(find "$CI_DEVELOPER_ID_SIGNED_APP_PATH" -maxdepth 1 -name '*.app' | head -1)
[ -d "$app" ] || fail "no .app in $CI_DEVELOPER_ID_SIGNED_APP_PATH"
plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
[ "$CI_TAG" = "mac-v$version" ] || fail "tag $CI_TAG doesn't match the app's version $version (MARKETING_VERSION in mac/Project.swift)"

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
staging="$out/WhatDo"
mkdir "$staging"
ditto "$app" "$staging/WhatDo.app"
ln -s /Applications "$staging/Applications"
dmg="$out/WhatDo-$version.dmg"
zip="$out/WhatDo-$version.zip"
hdiutil create -volname "WhatDo $version" -srcfolder "$staging" -fs HFS+ -format UDZO "$dmg"

# Notarizing the disk image covers the app in it too, so both get stapled.
echo "$NOTARY_KEY_BASE64" | base64 --decode > "$out/key.p8"
result=$(xcrun notarytool submit "$dmg" --key "$out/key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" \
  --wait --output-format json)
if [ "$(jq -r .status <<<"$result")" != Accepted ]; then
  echo "$result" >&2
  xcrun notarytool log "$(jq -r .id <<<"$result")" --key "$out/key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" >&2 || true
  fail "notarization didn't succeed"
fi
xcrun stapler staple "$dmg"
xcrun stapler staple "$staging/WhatDo.app"
ditto -c -k --keepParent "$staging/WhatDo.app" "$zip"

github() {
  curl -fsS -H "Authorization: Bearer $GITHUB_TOKEN" -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" "$@"
}
notes="Build $build of ${CI_COMMIT:-this commit}, notarized by Apple. Open the .dmg and drag WhatDo to Applications, then sign in to your WhatDo server."
request=$(jq -n --arg tag "$CI_TAG" --arg name "WhatDo for Mac $version" --arg body "$notes" \
  '{tag_name: $tag, name: $name, body: $body}')
# A rebuild of the tag finds its release already there and replaces the files.
release=$(github "$api/repos/$repo/releases/tags/$CI_TAG" 2>/dev/null) ||
  release=$(github -X POST "$api/repos/$repo/releases" -d "$request")
upload=$(jq -r '.upload_url | sub("\\{.*\\}$"; "")' <<<"$release")
for file in "$dmg" "$zip"; do
  name=$(basename "$file")
  for asset in $(jq -r --arg name "$name" '.assets[] | select(.name == $name) | .url' <<<"$release"); do
    github -X DELETE "$asset"
  done
  github -X POST -H "Content-Type: application/octet-stream" --data-binary "@$file" "$upload?name=$name" >/dev/null
done
echo "Published $(jq -r .html_url <<<"$release")"
