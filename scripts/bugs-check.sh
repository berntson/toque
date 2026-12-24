#!/bin/zsh
# One check for each bug found in the hunt of 23 December 2026 that can be seen from outside, in a
# scratch instance of the build (its own data, cookies and lists), never the user's running app.
# Needs a build (scripts/build.sh). Cleans up after itself.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-bugs.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP TOQUE_CACHE
mkdir -p "$TOQUE_HOME/cache" "$TMP/dl"   # an empty cache: no lists to compile here
T() { "$ROOT/bin/toque" "$@" 2>&1; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '${2:0:300}'"; fails=$((fails + 1)); fi; }
lacks() { if [[ "$2" != *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: '$3' is in '${2:0:300}'"; fails=$((fails + 1)); fi; }
quick() { local s=$EPOCHREALTIME; "${@:3}" >/dev/null 2>&1; local d=$((EPOCHREALTIME - s)); if (( d < $2 )); then echo "ok    $1 ($(printf %.1f $d) s)"; else echo "FAIL  $1: took $(printf %.1f $d) s"; fails=$((fails + 1)); fi; }
zmodload zsh/datetime
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -I test/bugs/serve.py "$P" "$ROOT/test/bugs" & S=$!
cleanup() {
  T quit >/dev/null
  kill $S 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
sleep 0.5
U="http://localhost:$P"
T settings set blocking.enabled false >/dev/null
T settings set dark.mode off >/dev/null
T new "$U/page.html" --downloads "$TMP/dl" >/dev/null
TAB=$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')

# Another instance's window size is not the user's, and Claude's hidden ones save none
FR() { defaults read net.berntson.agent-browser "NSWindow Frame BrowserWindow" 2>/dev/null; }
F0=$(FR); T emulate --viewport 700x500 >/dev/null; sleep 0.5
check "a hidden window's size is not kept for the user's" "$([[ "$(FR)" == "$F0" ]] && echo same)" "same"
T emulate --viewport 1240x768 >/dev/null

# Navigation
quick "goto #part does not hang" 5 T goto "$U/page.html#part"
check "it went there" "$(T url)" "#part"
quick "back over a #part does not hang" 5 T back
T goto "$U/page.html" >/dev/null
check "click says it opened a tab" "$(T click '#blank')" "Opened tab"
T close --mine --except "$TAB" >/dev/null; T tab "$TAB" >/dev/null
check "click says a dialog waits" "$(T click '#ask')" "The page asks"
T dialog dismiss >/dev/null
check "click says a download began" "$(T click '#file')" "Started a download"
T downloads wait --timeout 10 >/dev/null
T goto "$U/frames.html" >/dev/null; T downloads wait --timeout 10 >/dev/null; sleep 0.5
check "a file sent to a frame is saved" "$(ls "$TMP/dl")" "framed.txt"
T download "$U/long" --timeout 10 >/dev/null
check "a very long file name is shortened" "$(ls "$TMP/dl" | awk '{ print length($0) }' | sort -n | tail -1)" "24"
check "downloads are listed" "$(T downloads)" "framed.txt"
T goto "http://127.0.0.1:1/nothing" >/dev/null
check "goto waits for the error page" "$(T goto "http://127.0.0.1:1/nothing"; T eval document.title)" "Can't open page"
check "the page after a failed one opens" "$(T goto "$U/page.html"; T url)" "Bugs page"
T goto "http://127.0.0.1:1/nothing" >/dev/null
lacks "a failed page is no visit" "$(T history)" "127.0.0.1:1"

# Driving
T goto "$U/page.html" >/dev/null
check "choose: options that share a value" "$(T choose '#course' Logic; T eval 'course.options[course.selectedIndex].text')" "Logic
Logic"
T eval 'course.selectedIndex = 0; 1' >/dev/null; T fill Course=Logic >/dev/null
check "fill: options that share a value" "$(T eval 'course.selectedIndex')" "2"
T eval 'alpha.focus(); 1' >/dev/null; T type WRONG label=Beta --clear >/dev/null
check "type leaves the field it was not given" "$(T eval 'alpha.value')" "keepme"
N=$(T snapshot | grep -i ghost | grep -oE '[0-9]+' | head -1)
T eval 'holder.innerHTML = holder.innerHTML; 1' >/dev/null
check "fill refuses a control that is gone" "$(T fill "$N=ghost")" "run snapshot again"
for bad in "scroll down 99999999999" "hover nan nan" "drag 1e30,0 5,5" "emulate --scale nan" "emulate --viewport 1e9x1e9"; do
  lacks "refused, not a crash: $bad" "$(T ${=bad}; T url)" "not running"
  check "still there after: $bad" "$(T url)" "page.html"
done
T console --limit -1 >/dev/null; T code Bugs --context -500 >/dev/null
check "still there after negative counts" "$(T url)" "page.html"
quick "wait: a bad locator fails at once" 2 T wait --for 'css=[['
check "and says why" "$(T wait --for 'css=[[' --timeout 2)" "wait --for"
quick "wait: a script that does not parse fails at once" 2 T wait --js '(('
check "batch: Windows line ends" "$(printf 'url\r\nwhere\r\n' | T batch)" "\$ where"
check "batch: a batch inside keeps the rest" "$(printf 'url\nbatch\n' | T batch)" "page.html"
T eval 'pw.value = "FAKE-hunter2"; 1' >/dev/null
lacks "a password the page then shows: click" "$(T click '#showpw')" "FAKE-hunter2"
lacks "a password the page then shows: snapshot" "$(T snapshot)" "FAKE-hunter2"
check "a password the page then shows: eval" "$(T eval 'pw.value')" "eval is off"
check "a password the page then shows: copy" "$(T key cmd+c)" "copying is off"
T relaunch >/dev/null; sleep 1
lacks "a password the page then shows: relaunch" "$(T source)" "FAKE-hunter2"
T goto "$U/slow.html" >/dev/null
quick "code --source 1 fetches nothing else" 2 T code --source 1
check "ui run needs a tab of Claude's" "$(CLAUDE_CODE_SESSION_ID=other T ui run page.home)" "no target tab"
check "ui run refuses a value out of range" "$(T ui run newtab.opacity 500)" "takes a number from"

# Data
T history forget --all --apply >/dev/null
check "forgotten sites are gone" "$(sqlite3 "$TOQUE_HOME/browser.sqlite" "SELECT count(*) FROM sites WHERE settings = '{}'")" "0"
sqlite3 "$TOQUE_HOME/browser.sqlite" "INSERT INTO sites(host, added_at) VALUES('example.se', 0); INSERT INTO pages(site_id, url, title) SELECT id, 'https://example.se/', 'Övningar i logik' FROM sites WHERE host='example.se'; INSERT INTO visits(page_id, at) SELECT id, strftime('%s','now') FROM pages WHERE url='https://example.se/';"
check "history: å, ä and ö in either case" "$(T history övningar)" "example.se"
lacks "history: o is not ö" "$(T history ovningar)" "example.se"
T bookmarks add https://example.org/kant --title "Kant (SEP)" >/dev/null; T bookmarks add https://example.org/kant --tags ethics >/dev/null
check "a tag keeps the bookmark's title" "$(T bookmarks)" "Kant (SEP)"
for i in {1..30}; do echo "INSERT INTO pages(site_id, url, title) SELECT id, 'https://www.google.com/search?q=hegel$i', 'hegel $i' FROM sites WHERE host='google.com'; INSERT INTO visits(page_id, at, count) SELECT id, strftime('%s','now'), 9 FROM pages WHERE url='https://www.google.com/search?q=hegel$i';"; done > "$TMP/s.sql"
sqlite3 "$TOQUE_HOME/browser.sqlite" "INSERT INTO sites(host, added_at) VALUES('google.com', 0); INSERT INTO pages(site_id, url, title) SELECT id, 'https://example.se/hegel', 'Hegel' FROM sites WHERE host='example.se'; INSERT INTO visits(page_id, at) SELECT id, strftime('%s','now') - 400000 FROM pages WHERE url='https://example.se/hegel';" ".read $TMP/s.sql"
check "suggestions past many searches" "$(T suggest hegel)" "example.se/hegel"
F="$TOQUE_HOME/settings.json"
printf '// my note\n{\n  // dark\n  "dark.mode": "off", /* here */\n  "blocking.enabled": false\n}\n' > "$F"; sleep 0.3
T settings set dark.sepia 10 >/dev/null; T settings set dark.mode on >/dev/null; T settings unset blocking.enabled >/dev/null
check "settings keep their comments" "$(cat "$F")" "// my note"
check "and hold the new values" "$(tr -d ' \n' < "$F")" '"dark.mode":"on",/*here*/'
check "all of them" "$(T settings get dark.sepia; T settings get blocking.enabled)" "10
true"
printf '{\n  "keys": { "tab.new": "Mod+Shift+K" }\n}\n' > "$F"; sleep 0.5
check "a recorded key shows its ⌘" "$(T ui menus | grep 'New Tab')" "⇧⌘K"

# Sites
T settings set dark.mode off >/dev/null
T styles set localhost css 'h1 { color: rgb(1, 2, 3) }' >/dev/null
T goto "$U/csp.html" >/dev/null
check "site CSS under a strict policy" "$(T eval 'getComputedStyle(document.querySelector("h1")).color')" "rgb(1, 2, 3)"
check "a site with ü is kept as pages say it" "$(T site münchen.example images off --json; T sites)" "xn--mnchen-3ya.example"
T goto "$U/page.html" >/dev/null; T dark on >/dev/null; sleep 1.5
dark() { T eval 'getComputedStyle(document.documentElement).backgroundColor' "$@"; }
check "dark pages reach the frames" "$(dark --frame sub)" "$(dark)"
lacks "and are dark" "$(dark)" "rgba(0, 0, 0, 0)"
T dark off >/dev/null; sleep 1
check "and light again" "$(dark --frame sub)" "rgba(0, 0, 0, 0)"
T new "$U/page.html?two" >/dev/null; T zoom 150 >/dev/null
W=$(T eval innerWidth); for i in {1..20}; do [[ "$(T eval --tab "$TAB" innerWidth)" == "$W" ]] && break; sleep 0.1; done
check "zoom reaches the site's other tabs" "$(T eval --tab "$TAB" innerWidth)" "$W"

# Private windows (hopper#2467): changes last as long as the window
T new "$U/page.html?p" --private >/dev/null
PT=$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
B0=$(T sites); T zoom 170 >/dev/null; T dark on >/dev/null; T block off >/dev/null; sleep 0.5
check "private: zoom, dark and blocking work" "$(T dark; T eval innerWidth; T block)" "Dark pages on"
check "private: they outlast a page load" "$(T goto "$U/page.html?q" >/dev/null; sleep 0.5; T dark; T tabs --json | python3 -c "import json,sys; print('zoom', [t for w in json.load(sys.stdin)['windows'] for t in w['tabs'] if t['id'] == $PT][0].get('zoom'))" 2>/dev/null)" "Dark pages on"
check "private: nothing is saved" "$([[ "$(T sites)" == "$B0" ]] && echo same)" "same"
check "other windows keep their own" "$(T dark --tab "$TAB")" "Dark pages off"
T close --tab "$PT" >/dev/null
T new "$U/page.html?r" --private >/dev/null
check "private: the next one starts afresh" "$(T dark)" "Dark pages off"
T settings set privacy.privateSites remember >/dev/null; sleep 0.3; T dark on >/dev/null
check "private: remembered when the setting says so" "$(T dark --tab "$TAB")" "Dark pages on"
T dark off >/dev/null; T close >/dev/null

# Closing the last window (hopper#2466); a window shows briefly
S1() { python3 -c 'import json,sys; print([len(w["tabs"]) for w in json.load(open(sys.argv[1]))["windows"]])' "$TOQUE_HOME/session.json"; }
for i in 1 2 3; do
  if (( i == 1 )); then W1=$(T new "$U/page.html?w1" --window --for user >/dev/null; T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])'); T show --tab "$W1" >/dev/null
  else T new "$U/page.html?w$i" --tab "$W1" --for user >/dev/null; fi
done
sleep 0.5; T ui run window.close --tab "$W1" >/dev/null; sleep 0.8
check "closing the last window leaves nothing to restore" "$(S1)" "[]"
check "the menu offers the window back" "$(T ui menus | grep -i reopen)" "Reopen Closed Window"
T ui run tab.reopen >/dev/null; sleep 1
order() { T tabs | grep -oE 'page.html[?]w[0-9]' | tr '\n' ' '; }
check "and brings back all of it, in order" "$(order)" "page.html?w1 page.html?w3 page.html?w2"
check "which is the session again" "$(T quit >/dev/null; sleep 1; S1)" "[3]"

(( fails == 0 )) && echo "bugs-check: all passed" || { echo "bugs-check: $fails failed"; exit 1; }
