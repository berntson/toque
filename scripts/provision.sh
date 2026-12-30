#!/bin/zsh
# Has Xcode make the Mac app's provisioning profile, which syncing through iCloud needs (docs/SYNC.md): it
# registers this Mac and the app ID with your Apple developer team and downloads the profile, by building an
# empty app in the cache folder. Prints the profile's path, for TOQUE_PROFILE. Xcode must be signed in and the
# Mac unlocked. Again when the profile has run out, after a year.
#   TOQUE_TEAM=TEAMID TOQUE_CLOUD=iCloud.… provision.sh [APP-ID]      or both from BoltOns/ (apple-team, build.env)
# The container must exist, and be given to the app ID at developer.apple.com (Identifiers) after the first run,
# which stops there: Xcode's command line does neither.
set -euo pipefail
cd "${0:A:h}/.."
[[ -f BoltOns/build.env ]] && source BoltOns/build.env
ID="${1:-net.berntson.agent-browser}" CLOUD="${TOQUE_CLOUD:?name the iCloud container}"
TEAM="${TOQUE_TEAM:-$(cat BoltOns/apple-team 2>/dev/null || true)}"; [[ -n $TEAM ]] || { echo "TOQUE_TEAM=your team's ID"; exit 1; }
P="${TOQUE_BUILD_DIR:-$HOME/Library/Caches/ToqueBuild}/provision"; rm -rf "$P"; mkdir -p "$P/P.xcodeproj"
echo 'print("only for its profile")' > "$P/main.swift"
cat > "$P/P.entitlements" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.developer.icloud-services</key><array><string>CloudKit</string></array>
  <key>com.apple.developer.icloud-container-identifiers</key><array><string>$CLOUD</string></array>
  <key>com.apple.developer.aps-environment</key><string>development</string>
</dict></plist>
X
cat > "$P/P.xcodeproj/project.pbxproj" <<X
// !\$*UTF8*\$!
{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {
  A1 = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = main.swift; sourceTree = "<group>"; };
  A2 = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = P.app; sourceTree = BUILT_PRODUCTS_DIR; };
  A3 = {isa = PBXBuildFile; fileRef = A1; };
  A4 = {isa = PBXGroup; children = (A1, A2); sourceTree = "<group>"; };
  A5 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A3); runOnlyForDeploymentPostprocessing = 0; };
  A6 = {isa = PBXNativeTarget; buildConfigurationList = B1; buildPhases = (A5); buildRules = (); dependencies = (); name = P; productName = P; productReference = A2; productType = "com.apple.product-type.application"; };
  B1 = {isa = XCConfigurationList; buildConfigurations = (B2); defaultConfigurationName = Debug; };
  B2 = {isa = XCBuildConfiguration; buildSettings = { PRODUCT_NAME = P; PRODUCT_BUNDLE_IDENTIFIER = "$ID"; GENERATE_INFOPLIST_FILE = YES; CODE_SIGN_ENTITLEMENTS = P.entitlements; }; name = Debug; };
  B3 = {isa = XCConfigurationList; buildConfigurations = (B4); defaultConfigurationName = Debug; };
  B4 = {isa = XCBuildConfiguration; buildSettings = { SDKROOT = macosx; MACOSX_DEPLOYMENT_TARGET = 15.0; SWIFT_VERSION = 5.0; DEVELOPMENT_TEAM = $TEAM; CODE_SIGN_STYLE = Automatic; CODE_SIGN_IDENTITY = "Apple Development"; }; name = Debug; };
  C1 = {isa = PBXProject; buildConfigurationList = B3; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en, Base); mainGroup = A4; projectDirPath = ""; projectRoot = ""; targets = (A6); };
}; rootObject = C1; }
X
if ! xcodebuild -project "$P/P.xcodeproj" -target P -configuration Debug -arch arm64 -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  SYMROOT="$P/out" OBJROOT="$P/obj" build > "$P/log" 2>&1; then
  grep -E 'error:' "$P/log" | sort -u | cut -c1-400
  echo "no profile yet. If it says that the profile lacks the container: at developer.apple.com, Identifiers, $ID, iCloud, Configure, choose $CLOUD, save, and run this again"
  exit 1
fi
cp "$P/out/Debug/P.app/Contents/embedded.provisionprofile" "$P/Toque.provisionprofile"
rm -rf "$P/out" "$P/obj"   # another app with Toque's ID should not lie about
echo "$P/Toque.provisionprofile"
