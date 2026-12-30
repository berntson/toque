#!/bin/zsh
# Makes the download: Toque.app signed for other people's Macs, approved by Apple (notarized), in a disk
# image on the repository's Releases page. VERSION says which version; raise it and push first.
#   release.sh --try     everything but Apple and GitHub: the disk image, signed with what this Mac has
#   release.sh --hold    the real thing, Apple's approval included, but not published: to try before others get it
#   release.sh           the real thing
#   release.sh --notes FILE   the same, with what is new (Markdown) above the line on installing
# Needs a paid Apple developer membership, and once:
#   - a "Developer ID Application" certificate (Xcode, Settings, Accounts, the team, Manage Certificates, +)
#   - xcrun notarytool store-credentials toque-notary     (asks for the Apple ID, team and an app-specific password)
#   - gh, signed in
# Run in the public copy (scripts/share.sh), so that no bolt-on and nothing uncommitted gets in.
set -euo pipefail
cd "${0:A:h}/.."
TRY= HOLD= NEW=
case "${1:-}" in --try) TRY=1 ;; --hold) HOLD=1 ;; --notes) [[ -s ${2:-} ]] || { echo "release: no notes in ${2:-(no file)}"; exit 1; }; NEW="$(<"$2")"$'\n\n' ;; "") ;; *) echo "release.sh [--try | --hold | --notes FILE]"; exit 1 ;; esac
VERSION="$(<VERSION)"; TAG="v$VERSION"; PROFILE="${TOQUE_NOTARY:-toque-notary}"
stop() { echo "release: $1"; exit 1; }
[[ $VERSION =~ '^[0-9]+(\.[0-9]+){1,2}$' ]] || stop "VERSION is not a version: $VERSION"
[[ ! -e BoltOns ]] || stop "BoltOns/ is here: run this in the public copy"
REPO="$(git remote get-url origin 2>/dev/null | sed -E 's#^(https://github.com/|git@github\.com:)##; s#\.git$##')"
[[ $REPO == */* ]] || stop "no GitHub repository as origin"
if [[ -n $TRY ]]; then
  ID="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit } /Apple Development/ { d = d ? d : $2 } END { if (d) print d }' | head -1)"; ID="${ID:--}"
else
  [[ -z $(git status --porcelain) ]] || stop "commit first"
  [[ -n $HOLD ]] || { git fetch -q origin; [[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] || stop "push first: the download is built from what is on GitHub"; }
  ! gh release view "$TAG" -R "$REPO" >/dev/null 2>&1 || stop "$TAG is out already: raise VERSION"
  ID="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')"
  [[ -n $ID ]] || stop "no Developer ID Application certificate on this Mac"
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || stop "Apple's sign-in is missing: xcrun notarytool store-credentials $PROFILE"
fi

export TOQUE_BUILD_DIR="${TOQUE_RELEASE_DIR:-$HOME/Library/Caches/ToqueRelease}/build"
OUT="${TOQUE_BUILD_DIR:h}"; mkdir -p "$TOQUE_BUILD_DIR"
scripts/build.sh
rm -rf "$OUT/image"; mkdir -p "$OUT/image"
APP="$OUT/image/Toque.app"
ditto build-mac.noindex/Toque.app "$APP"
mkdir -p "$APP/Contents/Helpers"; cp bin/toque "$APP/Contents/Helpers/toque"   # the command, for you and your agent
plutil -insert ToqueReleases -string "$REPO" "$APP/Contents/Info.plist"

STAMP=(--timestamp); [[ -n $TRY ]] && STAMP=(--timestamp=none)
sign() { codesign --force --options runtime "${STAMP[@]}" --sign "$ID" "$@"; }
# From the inside out, each under its own name; only the app itself may ask for the camera and the rest.
sign --identifier net.berntson.agent-browser.cli "$APP/Contents/Helpers/toque"
sign "$APP/Contents/PlugIns/ToqueDock.docktileplugin"
RIGHTS=scripts/Toque.entitlements   # with syncing (TOQUE_CLOUD and a Developer ID TOQUE_PROFILE; docs/SYNC.md), what build.sh made of them
[[ ! -e "$APP/Contents/embedded.provisionprofile" ]] || RIGHTS="$TOQUE_BUILD_DIR/cloud.entitlements"
sign --entitlements "$RIGHTS" --identifier net.berntson.agent-browser "$APP"
codesign --verify --deep --strict "$APP"

approve() { xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait > "$OUT/notary.log" 2>&1; grep -q "^ *status: Accepted" "$OUT/notary.log" || { cat "$OUT/notary.log"; stop "Apple did not approve ${1:t}"; }; }
if [[ -z $TRY ]]; then
  ditto -c -k --keepParent "$APP" "$OUT/Toque.zip"; approve "$OUT/Toque.zip"
  xcrun stapler staple -q "$APP"
fi
ln -s /Applications "$OUT/image/Applications"
DMG="$OUT/Toque-$VERSION.dmg"; rm -f "$DMG"
hdiutil create -quiet -volname Toque -srcfolder "$OUT/image" -fs HFS+ -format UDZO "$DMG"
codesign --force "${STAMP[@]}" --sign "$ID" "$DMG"
if [[ -n $TRY ]]; then echo "tried: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' ')); not approved by Apple, not published"; exit 0; fi
approve "$DMG"; xcrun stapler staple -q "$DMG"
spctl --assess --type open --context context:primary-signature "$DMG" || stop "this Mac would still warn about the image"
spctl --assess --type execute "$APP" || stop "this Mac would still warn about the app"
if [[ -n $HOLD ]]; then echo "held: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' ')); approved by Apple, not published"; exit 0; fi
gh release create "$TAG" "$DMG" -R "$REPO" --target "$(git rev-parse HEAD)" --title "Toque $VERSION" \
  --notes "${NEW}Open the disk image and drag Toque to Applications. For Macs with Apple silicon, macOS 15 or later."
echo "published https://github.com/$REPO/releases/tag/$TAG"
