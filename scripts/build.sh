#!/bin/zsh
# Builds build-mac.noindex/Toque.app and bin/toque. Build products go to ~/Library/Caches.
# Signed by your Apple developer certificate, so the keychain and privacy permissions survive
# rebuilds (a password manager may also require it of the app it gives passwords to); else a local
# certificate; else ad hoc. BoltOns/build.env can name them.
set -euo pipefail
cd "${0:A:h}/.."
# TOQUE_BUILD_DIR keeps a second checkout (a worktree) from sharing the build products.
SCRATCH="${TOQUE_BUILD_DIR:-$HOME/Library/Caches/ToqueBuild/build}"
LOG="$SCRATCH/../build.log"
mkdir -p "$SCRATCH"
# TOQUE_BUILD_JOBS limits parallel compile jobs (e.g. 3 while many builds share the Mac).
JOBS=(); [[ -n "${TOQUE_BUILD_JOBS:-}" ]] && JOBS=(-j "$TOQUE_BUILD_JOBS")
# Say which SDK it was built with: Swift Package Manager records the oldest system instead, and macOS
# then draws the window's controls as they were before 2025 (hopper#1276). xcrun can't always say the version.
SDK_VERSION="$(xcrun --show-sdk-version 2>/dev/null || plutil -extract Version raw "$(xcrun --show-sdk-path)/SDKSettings.plist")"
(( ${SDK_VERSION%%.*} >= 27 )) || { echo "Toque needs Xcode 27 or its Command Line Tools; the ones in use are for macOS $SDK_VERSION. Update them, or choose others with xcode-select."; exit 1; }
SDK=(-Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VERSION")
if ! swift build -c release "${JOBS[@]}" "${SDK[@]}" --scratch-path "$SCRATCH" > "$LOG" 2>&1; then
  grep -E "error:|warning: unre" "$LOG" | grep -v "search path" | head -60
  echo "build failed (full log: $LOG)"
  exit 1
fi
BIN="$(swift build -c release "${SDK[@]}" --scratch-path "$SCRATCH" --show-bin-path)"

APP="build-mac.noindex/Toque.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" bin
cp "$BIN/ToqueApp" "$APP/Contents/MacOS/Toque"
# A fresh file, not one copied over: macOS remembers a binary's signature by its file, and kills a
# rewritten one with "Code Signature Invalid".
rm -f bin/toque && cp "$BIN/toque" bin/toque
cp -R Resources/pages Resources/vendor Resources/blocking "$APP/Contents/Resources/"
cp docs/{GUIDE,keys,LOGINS,DRIVING}.md "$APP/Contents/Resources/pages/"   # browser://guide
# SwiftPM resource bundles, if a package has any: the app finds them
# in Contents/Resources, `toque` beside itself in bin/.
for b in "$BIN"/*.bundle(N); do
  cp -R "$b" "$APP/Contents/Resources/"
  rm -rf "bin/${b:t}" && cp -R "$b" bin/
done

# The bundle's icon is the Canada hat, drawn by `toque hat draw` (Sources/Hats); others are chosen in settings.
ICONSET="$SCRATCH/AppIcon.iconset"
rm -rf "$ICONSET"
"$BIN/toque" hat draw canada "$ICONSET" > /dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# The Dock tile plug-in, so the chosen hat stays in the Dock while the app is closed.
PLUGIN="$APP/Contents/PlugIns/ToqueDock.docktileplugin/Contents"
mkdir -p "$PLUGIN/MacOS"
cp "$BIN/libToqueDock.dylib" "$PLUGIN/MacOS/ToqueDock"
cat > "$PLUGIN/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>net.berntson.agent-browser.docktile</string>
  <key>CFBundleName</key><string>ToqueDock</string>
  <key>CFBundleExecutable</key><string>ToqueDock</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
  <key>NSPrincipalClass</key><string>ToqueDockPlugIn</string>
</dict></plist>
PLIST

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>net.berntson.agent-browser</string>
  <key>CFBundleName</key><string>Toque</string>
  <key>CFBundleDisplayName</key><string>Toque</string>
  <key>CFBundleExecutable</key><string>Toque</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSDockTilePlugIn</key><string>ToqueDock.docktileplugin</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$(<VERSION)</string>
  <key>CFBundleVersion</key><string>$(<VERSION)</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSFileQuarantineEnabled</key><true/>
  <key>NSCameraUsageDescription</key><string>Websites you allow (video calls) can use the camera.</string>
  <key>NSMicrophoneUsageDescription</key><string>Websites you allow (calls, dictation) can use the microphone.</string>
  <key>NSLocationUsageDescription</key><string>Websites you allow (maps, store finders) can use your location.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
  <key>CFBundleURLTypes</key><array>
    <dict><key>CFBundleURLName</key><string>Web site URL</string>
      <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array></dict>
  </array>
  <key>CFBundleDocumentTypes</key><array>
    <dict><key>CFBundleTypeName</key><string>HTML document</string><key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key><array><string>public.html</string><string>public.xhtml</string></array></dict>
  </array>
</dict></plist>
PLIST
# BoltOns/build.env may say which certificate: SIGN_MATCH (a pattern for its name) and SIGN_FALLBACK
# (a local certificate). Without it, the first Apple Development certificate is used.
# TOQUE_CLOUD and TOQUE_PROFILE (docs/SYNC.md) name the iCloud container for syncing and the provisioning
# profile that allows it; without both, the app has no syncing and is otherwise whole.
SIGN_MATCH=. SIGN_FALLBACK=
[[ -f BoltOns/build.env ]] && source BoltOns/build.env
TEAM_IDENTITY="$(security find-identity -v -p codesigning | grep -E 'Apple Development: .*\(' | grep -E "$SIGN_MATCH" | awk '{ print $2; exit }' || true)"
IDENTITY="${TEAM_IDENTITY:-$SIGN_FALLBACK}"
CLOUD="${TOQUE_CLOUD:-}" PROFILE="${TOQUE_PROFILE:-}"
if [[ -n $CLOUD && -n $TEAM_IDENTITY && -f $PROFILE ]] && scripts/cloud-entitlements.py "$PROFILE" "$CLOUD" scripts/Toque.entitlements "$SCRATCH/cloud.entitlements"; then
  plutil -insert ToqueCloud -string "$CLOUD" "$APP/Contents/Info.plist"
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
  # From the inside out: only the app itself may have what the profile allows.
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP/Contents/PlugIns/ToqueDock.docktileplugin"
  codesign --force --options runtime --entitlements "$SCRATCH/cloud.entitlements" --timestamp=none --sign "$IDENTITY" --identifier net.berntson.agent-browser "$APP"
elif [[ -n $TEAM_IDENTITY ]] || { [[ -n $IDENTITY ]] && security find-identity -p codesigning | grep -q "$IDENTITY"; }; then
  # The hardened runtime (hopper#1461): no other program can load code into Toque or attach to it,
  # which matters because the password manager gives this app passwords. Camera, microphone and location then
  # need the entitlements file.
  codesign --force --deep --options runtime --entitlements scripts/Toque.entitlements \
    --timestamp=none --sign "$IDENTITY" --identifier net.berntson.agent-browser "$APP"
else
  echo "warning: no signing certificate; signing ad hoc, so macOS takes each build for a new app and asks for its permissions again (docs/GUIDE.md, Installing, has the free cure)"
  codesign --force --deep --options runtime --entitlements scripts/Toque.entitlements --sign - --identifier net.berntson.agent-browser "$APP"
fi
echo "built $APP and bin/toque"
