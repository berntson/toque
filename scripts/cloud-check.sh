#!/bin/zsh
# Syncing through real iCloud, with made-up data (test/cloud/main.swift): two pretend devices in the container's
# Development side, which no installed copy uses. The first run also makes the record type there, ready to be
# deployed (docs/SYNC.md). Needs TOQUE_CLOUD and TOQUE_PROFILE as scripts/build.sh does, and this Mac signed in to iCloud.
set -euo pipefail
cd "${0:A:h}/.."
SIGN_MATCH=.
[[ -f BoltOns/build.env ]] && source BoltOns/build.env
CLOUD="${TOQUE_CLOUD:?name the iCloud container}" PROFILE="${TOQUE_PROFILE:?scripts/provision.sh makes one}"
out="$HOME/Library/Caches/ToqueBuild/cloud-trial" APP="$HOME/Library/Caches/ToqueBuild/cloud-trial/Trial.app"; mkdir -p "$out" "$APP/Contents/MacOS"
TMP="$(mktemp -d /tmp/toque-cloud.XXXXXX)"; trap 'rm -rf "$TMP" "$APP"' EXIT
src=(Sources/BrowserCore/**/*.swift Sources/CloudSync/*.swift test/cloud/main.swift)
if [[ ! -x $out/trial || -n "$(find $src -newer "$out/trial" | head -1)" ]]; then
  swiftc -Onone -swift-version 5 -module-name BrowserCore -target arm64-apple-macos15.0 $src -lsqlite3 -o "$out/trial" 2> "$out/log" || { grep error: "$out/log" | head; exit 1; }
fi
cp "$out/trial" "$APP/Contents/MacOS/Trial"; cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
plutil -create xml1 "$APP/Contents/Info.plist"
for k v in CFBundleIdentifier net.berntson.agent-browser CFBundleExecutable Trial CFBundlePackageType APPL CFBundleName Trial CFBundleVersion 1 ToqueCloud "$CLOUD"; do plutil -insert $k -string "$v" "$APP/Contents/Info.plist"; done
scripts/cloud-entitlements.py "$PROFILE" "$CLOUD" scripts/Toque.entitlements "$TMP/e.plist"
plutil -replace 'com\.apple\.developer\.icloud-container-environment' -string Development "$TMP/e.plist"
id="$(security find-identity -v -p codesigning | grep -E 'Apple Development: .*\(' | grep -E "$SIGN_MATCH" | awk '{ print $2; exit }')"
codesign --force --options runtime --timestamp=none --entitlements "$TMP/e.plist" --sign "$id" "$APP" 2>/dev/null
TOQUE_HOME="$TMP/home" "$APP/Contents/MacOS/Trial"
