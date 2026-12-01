#!/bin/bash
# Xcode Cloud runs this after each xcodebuild action. After the archive action of a build started by a mac-v* tag, it
# exports the archive signed with Developer ID, notarizes it, and publishes it as that tag's GitHub release: a .dmg and
# a .zip.
#
# It signs and notarizes here because Xcode Cloud makes a Developer ID copy only in its Notarize post-action, which runs
# after this script; the Archive action's own exports are for development and the App Store. It signs with an exported
# Developer ID certificate because API keys can't use cloud-managed Developer ID certificates, whatever their role.
#
# Set in the workflow's Environment, the keys marked secret:
#   GITHUB_TOKEN                a fine-grained token with Contents: read and write on the repository
#   DEVELOPER_ID_P12_BASE64     a Developer ID Application certificate with its private key, base64-encoded
#                               (base64 -i DeveloperID.p12)
#   DEVELOPER_ID_P12_PASSWORD   the password it was exported with
#   NOTARY_KEY_ID               an App Store Connect API key for notarization: its key ID,
#   NOTARY_ISSUER_ID            its issuer ID,
#   NOTARY_KEY_BASE64           and its .p8 file, base64-encoded (base64 -i AuthKey_XXXX.p8)
# Optional: GITHUB_REPOSITORY (default junebash/WhatDo), GITHUB_API_URL (default https://api.github.com).
set -euo pipefail

[ "${CI_XCODEBUILD_ACTION:-}" = archive ] && [ "${CI_XCODEBUILD_EXIT_CODE:-1}" = 0 ] || exit 0
case "${CI_TAG:-}" in
  mac-v*) ;;
  *) echo "Not a mac-v* tag build, so no release."; exit 0 ;;
esac

fail() { echo "error: $*" >&2; exit 1; }
for name in GITHUB_TOKEN DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD NOTARY_KEY_ID NOTARY_ISSUER_ID NOTARY_KEY_BASE64; do
  [ -n "${!name:-}" ] || fail "set $name in the workflow's Environment"
done
[ -d "${CI_ARCHIVE_PATH:-}" ] || fail "no archive at '${CI_ARCHIVE_PATH:-}'"
repo=${GITHUB_REPOSITORY:-junebash/WhatDo}
api=${GITHUB_API_URL:-https://api.github.com}

out=$(mktemp -d)
keychain="$out/signing.keychain-db"
trap 'security delete-keychain "$keychain" 2>/dev/null; rm -rf "$out"' EXIT
echo "$NOTARY_KEY_BASE64" | base64 --decode > "$out/key.p8"

# A keychain of its own for the certificate, unlocked and searched by codesign.
echo "$DEVELOPER_ID_P12_BASE64" | base64 --decode > "$out/developer-id.p12"
keychain_password=$(uuidgen)
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$out/developer-id.p12" -k "$keychain" -P "$DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -k "$keychain_password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')

# DEVELOPMENT_TEAM from swift/Project.swift, through the generated project. Not CI_TEAM_ID, which is Xcode Cloud's own id
# for the team (a UUID), and Xcode Cloud's archive leaves its Team field empty.
team=$(xcodebuild -showBuildSettings -json -project "$(dirname "$0")/../WhatDo.xcodeproj" -target WhatDo |
  jq -r '.[0].buildSettings.DEVELOPMENT_TEAM // empty')
[ -n "$team" ] || fail "no DEVELOPMENT_TEAM in swift/Project.swift"

# Manual signing with no provisioning profile: the app's entitlements (sandbox, outgoing network) don't need one.
cat > "$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$team</string>
  <key>destination</key><string>export</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$CI_ARCHIVE_PATH" -exportOptionsPlist "$out/ExportOptions.plist" \
  -exportPath "$out/export"

app=$(find "$out/export" -maxdepth 1 -name '*.app' | head -1)
[ -d "$app" ] || fail "the Developer ID export has no .app"
plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
[ "$CI_TAG" = "mac-v$version" ] || fail "tag $CI_TAG doesn't match the app's version $version (MARKETING_VERSION in swift/Project.swift)"

staging="$out/WhatDo"
mkdir "$staging"
ditto "$app" "$staging/WhatDo.app"
ln -s /Applications "$staging/Applications"
dmg="$out/WhatDo-$version.dmg"
zip="$out/WhatDo-$version.zip"
hdiutil create -volname "WhatDo $version" -srcfolder "$staging" -fs HFS+ -format UDZO "$dmg"

# Notarizing the disk image covers the app in it too, so both get stapled.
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
