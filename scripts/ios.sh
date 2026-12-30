#!/bin/zsh
# The iPhone app (ios/; docs/IPHONE.md). `build` makes it for the simulator; `run` also installs and opens it
# there; `phone` builds it for the iPhone joined to this Mac, installs it and opens it. Signing for a
# phone needs an app ID and an Apple team of your own, in ios/Mine.xcconfig (ios/Toque.xcconfig says how).
# Blocking in Safari needs the app group registered with Apple, which only Xcode's window or the developer
# site can do; `phone --no-safari` installs without it (the Safari extensions then block nothing).
# `testflight` uploads the last commit to TestFlight for the account's own testers only (Apple shows it to nobody else),
# as the developer account signed in to Xcode; the app needs an entry on App Store Connect first. `--outside` makes a build
# that people outside the account can be given too, once Apple has reviewed it. `--archive` stops before uploading.
#   scripts/ios.sh icon | build | run [SIMULATOR] | phone [--no-safari] | testflight [--outside] [--archive]
# Build output goes to ~/Library/Caches/ToqueBuild/ios (TOQUE_IOS_BUILD), never here.
set -euo pipefail
cd "${0:A:h}/.."
mode="${1:-build}" device="${2:-iPhone 17}"
out="${TOQUE_IOS_BUILD:-$HOME/Library/Caches/ToqueBuild/ios}"
icon=ios/Toque/Assets.xcassets/AppIcon.appiconset/icon.png
# The Mac icon's hat, without its rounded corners, which iPhone cuts itself. PNGs are not kept in Git.
if [[ ! -f $icon || $mode == icon ]]; then
  [[ -x bin/toque ]] || { echo "Build the Mac side first (scripts/build.sh): it draws the icon." >&2; exit 1; }
  bin/toque hat draw canada "$icon" --size 1024 --full > /dev/null
fi
[[ $mode == icon ]] && exit 0
# ios/Toque.xcconfig, and ios/Mine.xcconfig over it: the last line that sets a name wins.
setting() { { cat ios/Toque.xcconfig; cat ios/Mine.xcconfig 2>/dev/null || true; } | sed -nE "s#^ *$1 *= *([^ /]+).*#\1#p" | tail -1; }
app_id="$(setting TOQUE_APP_ID)"
# Syncing through iCloud (docs/SYNC.md): the container in Mine.xcconfig, or a private file's (BoltOns/build.env).
cloud=()
[[ -n "$(setting TOQUE_CLOUD)" || ! -f BoltOns/build.env ]] || { c="$(source BoltOns/build.env; print -r -- "${TOQUE_CLOUD:-}")"; [[ -z $c ]] || cloud=("TOQUE_CLOUD=$c" TOQUE_ENTITLEMENTS=Cloud.entitlements); }
find_team() {
  team="${TOQUE_TEAM:-$(setting DEVELOPMENT_TEAM)}"; team="${team:-$(cat BoltOns/apple-team 2>/dev/null || true)}"
  [[ -n $team ]] || { echo "Whose copy is this? Make ios/Mine.xcconfig with your own app ID and Apple team: ios/Toque.xcconfig says how." >&2; exit 1; }
}
if [[ $mode == testflight ]]; then
  find_team
  inside=true archive_only=false
  for a in "${@:2}"; do case $a in
    --outside) inside=false ;; --archive) archive_only=true ;; *) echo "testflight takes --outside and --archive, not $a" >&2; exit 2 ;;
  esac; done
  [[ -z "$(git status --porcelain)" ]] || { echo "Commit first: TestFlight gets the last commit." >&2; exit 1; }
  number="$(date -u +%Y%m%d.%H%M)"   # rises with every upload, as Apple requires
  archive="$out/Toque.xcarchive"; rm -rf "$archive"
  xcodebuild -project ios/Toque.xcodeproj -scheme Toque -configuration Release -destination "generic/platform=iOS" \
    -derivedDataPath "$out" -archivePath "$archive" DEVELOPMENT_TEAM="$team" CURRENT_PROJECT_VERSION="$number" $cloud \
    -allowProvisioningUpdates -quiet archive
  # Apple refuses private methods: none of WebKit's underscored names may be in the app.
  if strings -a "$archive/Products/Applications/Toque.app/Toque" | grep -E '^_(set)?(NetworkConnectionIntegrity|networkConnectionIntegrity)'; then echo "a private WebKit method is in the app" >&2; exit 1; fi
  echo "Archived build $number ($(git rev-parse --short HEAD)): $archive"
  if $archive_only; then exit 0; fi
  plist="$out/testflight.plist"; rm -f "$plist"
  plutil -create xml1 "$plist"
  plutil -insert method -string app-store-connect "$plist"; plutil -insert destination -string upload "$plist"
  plutil -insert teamID -string "$team" "$plist"; plutil -insert signingStyle -string automatic "$plist"
  plutil -insert testFlightInternalTestingOnly -bool $inside "$plist"; plutil -insert manageAppVersionAndBuildNumber -bool false "$plist"
  if xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$plist" -exportPath "$out/testflight" -allowProvisioningUpdates > "$out/testflight.log" 2>&1
  then echo "Uploaded build $number; Apple takes a few minutes to process it."
  else grep -iE "error" "$out/testflight.log" | head -10 >&2; echo "upload failed: $out/testflight.log" >&2; exit 1; fi
  exit 0
fi
if [[ $mode == phone ]]; then
  find_team
  phone="$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /connected|available/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) { print $i; exit } }')"
  [[ -n $phone ]] || { echo "No iPhone found: plug it in, or put it on this network once it has been paired in Xcode, and unlock it." >&2; exit 1; }
  extra=(); [[ "${2:-}" == --no-safari ]] && extra=(CODE_SIGN_ENTITLEMENTS=)
  xcodebuild -project ios/Toque.xcodeproj -scheme Toque -configuration Release -destination "id=$phone" -derivedDataPath "$out" \
    DEVELOPMENT_TEAM="$team" $cloud $extra -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet build
  xcrun devicectl device install app --device "$phone" "$out/Build/Products/Release-iphoneos/Toque.app" -q
  xcrun devicectl device process launch --device "$phone" "$app_id" -q 2>/dev/null || echo "Installed; unlock the phone and open Toque there."
  exit 0
fi
xcodebuild -project ios/Toque.xcodeproj -scheme Toque -configuration "${CONFIG:-Debug}" -sdk iphonesimulator \
  -destination "platform=iOS Simulator,name=$device" -derivedDataPath "$out" -quiet build
app="$out/Build/Products/${CONFIG:-Debug}-iphonesimulator/Toque.app"
echo "Built $app"
[[ $mode == run ]] || exit 0
xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl install "$device" "$app"
xcrun simctl launch --terminate-running-process "$device" "$app_id"
