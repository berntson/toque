#!/bin/zsh
# What a page may not do unasked, in a scratch instance of the build: open another app (hopper#2576), or
# come over plain http (hopper#2575); and that a command says when WebKit warns about a page. The parts that
# need the internet (http.badssl.com, Google's test page for phishing) are left out offline. No window shows.
# Needs a build (scripts/build.sh). Cleans up after itself.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-safety.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP TOQUE_CACHE
mkdir -p "$TOQUE_HOME/cache" "$TMP/www"
T() { "$ROOT/bin/toque" "$@" 2>&1; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '${2:0:300}'"; fails=$((fails + 1)); fi; }
lacks() { if [[ "$2" != *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: '$3' is in '${2:0:300}'"; fails=$((fails + 1)); fi; }
# An app of the check's own, for an address nothing else opens: it writes down that it was opened.
SCHEME="toquecheck$$"
# Not in /tmp: macOS registers no apps there.
APPS="$(mktemp -d "$HOME/Library/Caches/toque-safety.XXXXXX")"
APP="$APPS/Check App.app"; mkdir -p "$APP/Contents/MacOS"
cat > "$TMP/app.swift" <<S
import AppKit
class D: NSObject, NSApplicationDelegate {
    func application(_ a: NSApplication, open urls: [URL]) { try? urls.map(\.absoluteString).joined().write(toFile: "$TMP/opened", atomically: true, encoding: .utf8); a.terminate(nil) }
}
let d = D(); NSApplication.shared.delegate = d; NSApplication.shared.setActivationPolicy(.prohibited); NSApplication.shared.run()
S
swiftc "$TMP/app.swift" -o "$APP/Contents/MacOS/app" || exit 1
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>example.toque.check</string>
<key>CFBundleName</key><string>Check App</string><key>CFBundleExecutable</key><string>app</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>check</string><key>CFBundleURLSchemes</key><array><string>$SCHEME</string></array></dict></array></dict></plist>
P
codesign -s - "$APP" 2>/dev/null
REG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
$REG -f "$APP"
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
echo "<title>Itself</title><script>setTimeout(() => location = '${SCHEME}:itself', 200)</script>" > "$TMP/www/itself.html"
echo "<title>Fake</title><a id=a href='${SCHEME}:fake'>x</a><script>setTimeout(() => a.click(), 200)</script>" > "$TMP/www/fake.html"
echo "<title>Link</title><a id=a href='${SCHEME}:link'>Go</a>" > "$TMP/www/link.html"
echo "<title>Framed</title><iframe src=itself.html></iframe><iframe src=fake.html></iframe>" > "$TMP/www/framed.html"
python3 -I -m http.server "$P" --bind 127.0.0.1 --directory "$TMP/www" >/dev/null 2>&1 & S=$!
cleanup() {
  T quit >/dev/null
  kill $S 2>/dev/null
  $REG -u "$APP"
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP" "$APPS"
}
trap cleanup EXIT
sleep 0.5
U="http://localhost:$P"
T settings set blocking.enabled false >/dev/null
opened() { local i; for i in {1..${1:-6}}; do [[ -e "$TMP/opened" ]] && { cat "$TMP/opened"; rm -f "$TMP/opened"; return; }; sleep 0.25; done; echo nothing; }
# The page acts 0.2 s in, later in a hidden window or on a busy Mac: up to 3 s.
said() { local w; T open "$U/$1" >/dev/null; for _ in {1..15}; do sleep 0.2; w="$(T where)"; [[ "$w" == *"wanted to open"* ]] && break; done; print -r -- "$w"; }
check "a page goes to an app by itself: said" "$(said itself.html)" "wanted to open Check App with a ${SCHEME}: address"
check "and not opened" "$(opened)" "nothing"
check "a page clicks its own link: said" "$(said fake.html)" "wanted to open Check App"
check "and not opened" "$(opened)" "nothing"
T open "$U/framed.html" >/dev/null
check "nor from a frame" "$(opened)" "nothing"
T open "$U/link.html" >/dev/null; T click '#a' >/dev/null
check "Claude's own click opens it" "$(opened 20)" "${SCHEME}:link"
echo "<title>None</title><a id=a href='${SCHEME}none:x'>Go</a>" > "$TMP/www/none.html"
T open "$U/none.html" >/dev/null
check "an address no app opens: said, with no dialog on the screen" "$(T click '#a'; sleep 0.5; T where)" "this Mac has none for it"
T site localhost apps "mailto $SCHEME" >/dev/null
T open "$U/itself.html" >/dev/null
check "a site allowed to opens it" "$(opened 20)" "${SCHEME}:itself"
T site localhost apps mailto >/dev/null; T open "$U/itself.html" >/dev/null
check "another kind of address is not covered" "$(opened)" "nothing"

lacks "this Mac's own pages are not called insecure" "$(T open "$U/link.html")" "Not secure"
if curl -sfm 8 -o /dev/null http://http.badssl.com/; then
  check "Claude's hidden tab: http is said" "$(T open http://http.badssl.com/)" "Not secure: this page came over http"
  # A tab of the user's that nobody has shown: the warning is up in it.
  check "the user's tab: asked first" "$(T new http://http.badssl.com/ --for user --note check)" "asks the user first"
  TAB="$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')"
  check "leaving the warning for another page: that page" "$(T open "$U/link.html" --tab "$TAB"; sleep 1; T where --tab "$TAB")" "Link"
  T open http://http.badssl.com/ --tab "$TAB" >/dev/null; T site http.badssl.com http allow >/dev/null   # which loads the page again
  check "a site allowed: opens" "$(T open http://http.badssl.com/ --tab "$TAB"; sleep 1; T where --tab "$TAB")" "Not secure: this page came over http"
  T close >/dev/null
else echo "skip  http.badssl.com can't be reached"; fi
if curl -sfm 8 -o /dev/null https://testsafebrowsing.appspot.com/s/phishing.html; then
  check "a deceptive site: said" "$(T new https://testsafebrowsing.appspot.com/s/phishing.html)" "Deceptive Website Warning"
  lacks "and no longer said on the next page" "$(T open "$U/link.html")" "warns"
fi
(( fails == 0 )) || { echo "$fails failed"; exit 1; }
echo "safety-check: all ok"
