#!/bin/zsh
# Syncing between whole apps, with a folder in place of iCloud (docs/SYNC.md): two scratch Macs, and with
# --phone the iPhone app in the simulator that is on. Bookmarks, history, a site's choice, tabs, a page sent
# each way, forgetting and turning it off. Needs scripts/build.sh (and scripts/ios.sh build). scripts/sync-check.sh tries the merging itself, harder.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD" TMP="$(mktemp -d /tmp/toque-sync-apps.XXXXXX)"
export TOQUE_SYNC_FOLDER="$TMP/cloud"
unset TOQUE_SETTINGS_DIR TOQUE_APP
A() { TOQUE_HOME="$TMP/a" "$ROOT/bin/toque" "$@" 2>&1; }
B() { TOQUE_HOME="$TMP/b" "$ROOT/bin/toque" "$@" 2>&1; }
mark() { $1 bookmarks --json | python3 -c 'import json, sys; print(next(b["id"] for b in json.load(sys.stdin) if sys.argv[1] in b["url"]))' "$2"; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "  ok    $1"; else echo "  FAIL  $1: wanted '$3', got '${2:0:300}'"; (( fails++ )); fi }
lacks() { if [[ "$2" != *"$3"* ]]; then echo "  ok    $1"; else echo "  FAIL  $1: '$3' is there"; (( fails++ )); fi }
# Asks until the answer holds what is wanted: the apps look once a second.
soon() { local r; for i in {1..40}; do r="$("${@:3}")"; [[ "$r" == *"$2"* ]] && break; sleep 0.25; done; check "$1" "$r" "$2"; }
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir -p "$TMP/www" "$TMP/cloud"; for n in one two three four five private; do echo "<title>Page $n</title>$n" > "$TMP/www/$n.html"; done
python3 -I -m http.server "$P" --bind 127.0.0.1 -d "$TMP/www" >/dev/null 2>&1 & S=$!
sim= ; [[ "${1:-}" == --phone ]] && sim="${2:-iPhone 17}"
ID="$(plutil -extract CFBundleIdentifier raw "${TOQUE_IOS_BUILD:-$HOME/Library/Caches/ToqueBuild/ios}/Build/Products/Debug-iphonesimulator/Toque.app/Info.plist" 2>/dev/null)"
cleanup() {
  A quit >/dev/null; B quit >/dev/null; kill $S 2>/dev/null
  [[ -n $sim ]] && xcrun simctl terminate "$sim" "$ID" 2>/dev/null
  for h in "$TMP/a" "$TMP/b"; do
    store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$h")
    rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store"
  done
  rm -rf "$TMP"
}
trap cleanup EXIT
sleep 0.5; U="http://127.0.0.1:$P"
A bookmarks add https://a.example/ --title "From A" --as user >/dev/null
B bookmarks add https://b.example/ --title "From B" --as user >/dev/null
# A window of the user's own is one on the screen: each shows for a moment, as in jar-check.sh.
A new "$U/one.html" --window --for user >/dev/null; A show >/dev/null
B new "$U/two.html" --window --for user >/dev/null; B show >/dev/null
# What `toque` opens counts as Claude's browsing, so the user's visit is written in.
visit() { sqlite3 "$TMP/$1/browser.sqlite" "INSERT OR IGNORE INTO sites(host, added_at) VALUES('read.example', 1); INSERT OR IGNORE INTO pages(site_id, url, title) SELECT id, '$2', 'Read' FROM sites WHERE host='read.example'; INSERT INTO visits(page_id, at, count, actor) SELECT id, unixepoch('subsec'), 1, 'user' FROM pages WHERE url='$2';"; }
visit a https://read.example/by-user
A new "$U/five.html" --note "Claude's" >/dev/null
check "off until it is turned on" "$(A sync)" "Off"
A settings set sync.icloud on >/dev/null; B settings set sync.icloud on >/dev/null
soon "A gets B's bookmark" "From B" A bookmarks
soon "B gets A's bookmark" "From A" B bookmarks
soon "B sees A's tab" "one.html" B sync tabs
lacks "but not Claude's" "$(B sync tabs)" "five.html"
soon "A sees B's tab" "two.html" A sync tabs
soon "and says it is synced" "Synced" A sync
soon "B has A's visit" "read.example" B history
lacks "but not Claude's visits" "$(B history)" "five.html"
A bookmarks edit "$(mark A b.example)" --title "Renamed on A" --as user >/dev/null
soon "a change goes over" "Renamed on A" B bookmarks
B site x.example dark on --as user >/dev/null
soon "a site's choice goes over" "dark" A site x.example
B bookmarks remove "$(mark B a.example)" --as user >/dev/null
for i in {1..40}; do [[ "$(A bookmarks)" != *a.example* ]] && break; sleep 0.25; done
lacks "a removed bookmark goes" "$(A bookmarks)" "a.example"
name="$(A sync --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["devices"][0]["name"])')"
check "a page is sent" "$(A send "$U/three.html" --to "$name")" "Sent to"
soon "and opens in a tab there" "three.html" B tabs
sleep 2.5
check "once" "$(B tabs | grep -c three.html)" "1"
check "only a web page can be" "$(A send file:///etc/hosts)" "only a web page"
check "the menu offers it" "$(A ui menus)" "Send to $name"
check "and the other's tabs" "$(A ui menus)" "Tabs on $name"
if [[ -n $sim ]]; then
  app="${TOQUE_IOS_BUILD:-$HOME/Library/Caches/ToqueBuild/ios}/Build/Products/Debug-iphonesimulator/Toque.app"
  xcrun simctl install "$sim" "$app"; mkdir -p "$TMP/p/cache/lists"
  for id in $(sed -n 's/^ *List(id: "\([^"]*\)".*/\1/p' Sources/BrowserCore/Blocking/Blocklists.swift); do echo '! made up' > "$TMP/p/cache/lists/$id.txt"; done
  echo '||ads.example^' >> "$TMP/p/cache/lists/ublock.txt"   # the steps wait for the blocker, which needs a rule
  go() {
    cat > "$TMP/steps"; rm -f "$TMP/steps.out"
    SIMCTL_CHILD_TOQUE_HOME="$TMP/p" SIMCTL_CHILD_TOQUE_SYNC_FOLDER="$TMP/cloud" SIMCTL_CHILD_TOQUE_TRIAL="$TMP/steps" xcrun simctl launch --terminate-running-process "$sim" "$ID" >/dev/null
    for i in {1..200}; do [[ -f "$TMP/steps.out" ]] && break; sleep 0.2; done; cat "$TMP/steps.out" 2>/dev/null || echo "never finished"
  }
  B quit >/dev/null   # so that there is one Mac to send to: its tabs are still listed, and A's come first
  out=("${(@f)$(go <<X
private $U/private.html
open $U/four.html
run settings set sync.icloud on
sync
sleep 2
devices
run bookmarks
send
sync
X
)}"); out+=("" "" "" "" "" "" "" "")
  check "iPhone: joins" "$out[4]" "Synced"
  check "iPhone: sees a Mac's tabs" "$out[6]" "one.html"
  check "iPhone: has the bookmarks" "$out[7]" "Renamed on A"
  check "iPhone: sends its page" "$out[8]" "Sent to"
  soon "a Mac sees the iPhone's tab" "four.html" A sync tabs
  lacks "but not a private one" "$(A sync tabs)" "private.html"
  phone="$(A sync --json | python3 -c 'import json,sys; print(next(d["id"] for d in json.load(sys.stdin)["devices"] if d["kind"] == "iphone"))')"
  check "a Mac sends to it" "$(A send "$U/five.html" --to "$phone")" "Sent to"
  sleep 1.5
  out=("${(@f)$(go <<X
sync
sleep 2
tab 0
eval document.title
count
X
)}")
  check "iPhone: it opens there" "$(python3 -c 'import json,sys; print([t["url"] for t in json.load(open(sys.argv[1]))])' "$TMP/p/tabs/tabs.json" 2>/dev/null) $out" "five.html"
fi
[[ -n $sim ]] && { B new "$U/two.html" --window --for user >/dev/null; B show >/dev/null; }
A history forget --host read.example --apply >/dev/null
soon "B is still there" "tab" B sync tabs
for i in {1..40}; do [[ "$(B history)" != *read.example* ]] && break; sleep 0.25; done
lacks "forgotten on one, forgotten on both" "$(B history)" "read.example"
check "erasing asks first" "$(A sync erase)" "Would delete"
A sync erase --apply >/dev/null
soon "erasing turns it off everywhere" "Off" B sync
check "and keeps the bookmarks" "$(B bookmarks)" "Renamed on A"
check "with nothing left in the cloud" "$(ls "$TMP/cloud" | wc -l | tr -d ' ')" "0"
(( fails == 0 )) && echo "sync-apps-check: all passed" || { echo "sync-apps-check: $fails failed"; exit 1; }
