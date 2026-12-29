#!/bin/bash
# Builds one of the apps for TestFlight. Usage, on a Mac, after `tuist generate`:
#   ./testflight.sh mac|iphone <build number> <out dir>            exports the signed .pkg or .ipa to <out dir>
#   ./testflight.sh mac|iphone <build number> <out dir> --upload   uploads it to App Store Connect instead
#
# The archive isn't signed with a certificate; only the export is, with Apple Distribution. Signing the archive
# automatically needs an Apple Development certificate, and on a fresh Mac Xcode creates a new one each time, until the
# account reaches its limit and the archive fails.
#
# Needs an Apple Distribution certificate with its private key in the keychain, and an App Store Connect API key in
# ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (its .p8 file, as an absolute path), with the team in APPLE_TEAM_ID. On an
# Amp Mac satellite, mac_sidecar "signing" sets all of these up.
set -euo pipefail

usage() { sed -n '2,4s/^# *//p' "$0" >&2; exit 2; }
[ $# = 3 ] || { [ $# = 4 ] && [ "$4" = --upload ]; } || usage
[[ $2 =~ ^[1-9][0-9]*$ ]] || usage
case $1 in
  # Ad hoc, because the export takes the sandbox entitlements from the archive's signature.
  mac) scheme=WhatDo platform=macOS signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=-) ;;
  # Unsigned: iOS doesn't allow ad hoc, and the app has no entitlements of its own to keep.
  iphone) scheme=WhatDoPhone platform=iOS signing=(CODE_SIGNING_ALLOWED=NO) ;;
  *) usage ;;
esac
: "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_PATH:?}" "${APPLE_TEAM_ID:?}"
destination=export
[ $# = 3 ] || destination=upload
mkdir -p "$3"
out=$(cd "$3" && pwd)
cd "$(dirname "$0")"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcodebuild archive -quiet -workspace WhatDo.xcworkspace -scheme "$scheme" -destination "generic/platform=$platform" \
  -archivePath "$work/WhatDo.xcarchive" CURRENT_PROJECT_VERSION="$2" "${signing[@]}"

cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$APPLE_TEAM_ID</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$work/WhatDo.xcarchive" -exportOptionsPlist "$work/ExportOptions.plist" \
  -exportPath "$out" -allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
