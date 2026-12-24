#!/bin/zsh
# The iPhone app (ios/; docs/IPHONE.md). `build` makes it for the simulator; `run` also installs and opens it
# there; `phone` builds it for the iPhone joined to this Mac, installs it and opens it. Signing for a
# phone needs an Apple developer team: TOQUE_TEAM, or the file BoltOns/apple-team.
# Blocking in Safari needs the app group registered with Apple, which only Xcode's window or the developer
# site can do; `phone --no-safari` installs without it (the Safari extensions then block nothing).
#   scripts/ios.sh icon | build | run [SIMULATOR] | phone [--no-safari]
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
if [[ $mode == phone ]]; then
  team="${TOQUE_TEAM:-$(cat BoltOns/apple-team 2>/dev/null || true)}"
  [[ -n $team ]] || { echo "Which developer team? TOQUE_TEAM=… or BoltOns/apple-team." >&2; exit 1; }
  phone="$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /connected|available/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) { print $i; exit } }')"
  [[ -n $phone ]] || { echo "No iPhone is connected: plug it in and unlock it." >&2; exit 1; }
  extra=(); [[ "${2:-}" == --no-safari ]] && extra=(CODE_SIGN_ENTITLEMENTS=)
  xcodebuild -project ios/Toque.xcodeproj -scheme Toque -configuration Release -destination "id=$phone" -derivedDataPath "$out" \
    DEVELOPMENT_TEAM="$team" $extra -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet build
  xcrun devicectl device install app --device "$phone" "$out/Build/Products/Release-iphoneos/Toque.app" -q
  xcrun devicectl device process launch --device "$phone" net.berntson.agent-browser.phone -q 2>/dev/null || echo "Installed; unlock the phone and open Toque there."
  exit 0
fi
xcodebuild -project ios/Toque.xcodeproj -scheme Toque -configuration "${CONFIG:-Debug}" -sdk iphonesimulator \
  -destination "platform=iOS Simulator,name=$device" -derivedDataPath "$out" -quiet build
app="$out/Build/Products/${CONFIG:-Debug}-iphonesimulator/Toque.app"
echo "Built $app"
[[ $mode == run ]] || exit 0
xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl install "$device" "$app"
xcrun simctl launch --terminate-running-process "$device" net.berntson.agent-browser.phone
