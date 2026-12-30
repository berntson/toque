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

# A page that runs no more script (its own site, so its own process): asked now, answered at the end
STUCK=$(T new "http://127.0.0.1:$P/tall.html?stuck" >/dev/null; T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
sleep 2; { T text --tab "$STUCK" > "$TMP/stuck"; } & ASKED=$!
T tab "$TAB" >/dev/null
# And an app that stops for 22 seconds says where it was
HANG="$(mktemp -d /tmp/toque-hang.XXXXXX)"; mkdir -p "$HANG/cache"
{ TOQUE_HOME="$HANG" TOQUE_TEST_HANG=22 "$ROOT/bin/toque" new "$U/page.html" >/dev/null 2>&1; sleep 26; TOQUE_HOME="$HANG" "$ROOT/bin/toque" quit >/dev/null 2>&1; } & HUNG=$!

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
wait $ASKED; quick "a stuck page, asked again, says so at once" 5 T text --tab "$STUCK"; T close --tab "$STUCK" >/dev/null   # the relaunch would end it
T relaunch >/dev/null; sleep 1
lacks "a password the page then shows: relaunch" "$(T source)" "FAKE-hunter2"
T goto "$U/slow.html" >/dev/null
quick "code --source 1 fetches nothing else" 2 T code --source 1
check "ui run needs a tab of Claude's" "$(CLAUDE_CODE_SESSION_ID=other T ui run page.home)" "no target tab"
check "ui run refuses a value out of range" "$(T ui run newtab.opacity 500)" "takes a number from"

# A tab opened for the user is not Claude's to navigate (hopper#2427)
T new "$U/page.html?theirs" --for user >/dev/null; THEIRS=$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
T open "$U/page.html?mine" >/dev/null
check "open leaves the tab made for the user" "$(T url --tab "$THEIRS")" "?theirs"
check "and goes in one of Claude's" "$(T url)" "?mine"
T close >/dev/null; T tab "$THEIRS" >/dev/null; T open "$U/page.html?asked" >/dev/null
check "unless Claude is told to use it" "$(T url --tab "$THEIRS")" "?asked"
T close --tab "$THEIRS" >/dev/null; T tab "$TAB" >/dev/null

# The whole page in a picture (hopper#2476), covered clicks (hopper#2416), slow uploaders (hopper#580)
T goto "$U/tall.html" >/dev/null
check "a covered click names what covers it" "$(T click '#under')" 'covered by dialog#notice "Terms of use"'
T eval 'notice.remove(); scrollTo(0, 700); 1' >/dev/null
T shot "$TMP/full.png" --full >/dev/null
check "shot --full draws the page to its end" "$(python3 -I test/bugs/last-pixel.py "$TMP/full.png")" "red"
check "and leaves the page where it was" "$(T eval '[scrollY, innerHeight < 2000].join()')" "700,true"
T goto "$U/tall.html?late" >/dev/null; echo x > "$TMP/late.txt"
check "upload waits for a slow uploader" "$(T upload "$TMP/late.txt" '#under')" "Gave the page 1 file"
T goto "$U/tall.html?never" >/dev/null
check "upload says when no chooser opened" "$(T upload "$TMP/late.txt" '#under')" "Nothing is uploaded yet"
T goto "$U/page.html" >/dev/null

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

# A page that is dark by itself keeps its own colours (hopper#2487)
T site localhost dark unset >/dev/null; T settings set dark.mode on >/dev/null; T dark
LOOK='JSON.stringify([getComputedStyle(logo).fill, document.documentElement.getAttribute("data-darkreader-scheme")])'
seen() { T goto "$U/dark.html?$1" >/dev/null; sleep 2; T eval "$LOOK"; }
check "dark by itself: left alone, its white logo white" "$(seen night)" '["rgb(255, 255, 255)",null]'
check "and when only the box around it all is dark" "$(seen wrap)" '["rgb(255, 255, 255)",null]'
check "its own switch to light: darkened" "$(seen night >/dev/null; T eval 'document.documentElement.className = ""; 1' >/dev/null; sleep 2; T eval "$LOOK")" '"dark"]'
check "and back: left alone" "$(T eval 'document.documentElement.className = "night"; 1' >/dev/null; sleep 2; T eval "$LOOK")" '["rgb(255, 255, 255)",null]'
check "a light page: darkened" "$(seen plain)" '"dark"]'
# In a ghost window, and not with the screen locked: Dark Reader waits with a page that is hidden. (ios-check has it too.)
T new "$U/dark.html?plain" --ghost >/dev/null; sleep 2
if [[ "$(T eval 'document.hidden')" == *true* || "$(T eval 'document.hidden')" == *1* ]]; then echo "skip  a background from a variable, marked important (the screen is locked or asleep)"
else check "a background from a variable, marked important: dark too" "$(T eval 'getComputedStyle(note).backgroundColor')" "rgb(27, 30, 31)"; fi
T close >/dev/null; T tab "$TAB" >/dev/null
check "a light page with a dark top: darkened" "$(seen hero)" '"dark"]'
check "a dark page of light boxes: darkened" "$(seen boxes)" '"dark"]'
T goto "$U/dark.html?logos" >/dev/null; sleep 3
check "a dark logo is turned light, other pictures kept" "$(T eval '[inked, onpicture, mixed, solid, blue].map((i) => i.hasAttribute("data-toque-logo") ? "turned" : "kept").join()')" "turned,kept,kept,kept,turned"
check "a site turned on by hand: darkened anyway" "$(T goto "$U/dark.html?night" >/dev/null; T dark on >/dev/null; sleep 2; T eval "$LOOK")" '"dark"]'
T site localhost dark unset >/dev/null; T settings set dark.mode off >/dev/null

check "a stuck page says so" "$(cat "$TMP/stuck")" "the page is not answering"
check "and other tabs still work" "$(T url --tab "$TAB")" "localhost"
wait $HUNG
check "a hang is written down" "$(cat "$HANG/hangs.log" 2>&1)" "the main thread is at"
check "with where it was" "$(cat "$HANG/hangs.log" 2>&1)" "sleep"
rm -rf "$HANG"

# Back to the desktop version from an m. address (hopper#2481)
T open "http://m.shop.localhost:$P/page.html?q=1" >/dev/null
T ui run mobile.toggle >/dev/null; sleep 1.5
check "the mobile version is kept for the site, not its m. address" "$(T site shop.localhost)" "mobile"
T ui run mobile.toggle >/dev/null; sleep 1.5
check "desktop leaves the m. address, same page" "$(T url)" "http://shop.localhost:$P/page.html?q=1"
lacks "and nothing is left set" "$(T site m.shop.localhost)" "mobile"

# Searching the text of pages read (hopper#490): only the user's, never one marked no-store, gone with the history
# (a reload from the menu, well after `toque` last drove the tab, is the user's own visit)
READ=$(T new "$U/read.html" --for user >/dev/null; T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
BANK=$(T new "$U/bank.html" --for user >/dev/null; T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
sleep 8.5; T ui run page.reload --tab "$READ" >/dev/null; sleep 5
check "no text is kept until asked for" "$(T history marzipan --text)" "No page's text is kept"
T settings set history.text true >/dev/null
T ui run page.reload --tab "$READ" >/dev/null; T ui run page.reload --tab "$BANK" >/dev/null; T new "$U/page.html" >/dev/null; sleep 6
check "history finds a page by its text" "$(T history marzi bake --text)" "Some words about marzipan cake"
lacks "without the page's menus" "$(T history marzipan --text --json)" "menu"
check "a page not to be stored is not kept" "$(T history sultana --text)" "No page you read"
check "nor is Claude's" "$(sqlite3 "$TOQUE_HOME/history-text.sqlite" 'select count(*) from texts')" "1"
T history forget "$U/read.html" --apply >/dev/null
check "forgotten with the history" "$(T history marzipan --text)" "No page you read"
check "index and file too" "$(sqlite3 "$TOQUE_HOME/history-text.sqlite" "create virtual table temp.v using fts5vocab(main, words, row); select (select count(*) from v) + (select count(*) from texts)"; grep -c marzipan "$TOQUE_HOME"/history-text.sqlite* | grep -vc ':0')" "0
0"
T close --tab "$READ" >/dev/null; T close --tab "$BANK" >/dev/null; T settings set history.text false >/dev/null

# Keeping sites from following the mouse (hopper#2516)
T new "$U/mouse.html" >/dev/null
seen() { T hover 200 200 >/dev/null; T hover 260 240 >/dev/null; T eval 'JSON.stringify(seen())'; }
check "the mouse is seen when the setting is off" "$([[ "$(seen)" == *'"moves":0'* ]] || echo seen)" "seen"
T settings set privacy.blockMouseMoves true >/dev/null; T reload >/dev/null; sleep 0.5; M=$(seen)
check "and not when it is on" "$M" '"moves":0'
check "entering an element still is" "$M" '"over":true'
check "nor in a frame" "$(T hover 100 480 >/dev/null; T hover 140 500 >/dev/null; T eval 'JSON.stringify(seen())')" '"frame":0'
T drag 200,200 300,260 >/dev/null
check "dragging is seen" "$(T eval 'JSON.stringify(seen())')" '"drag":true'
N=$(T eval 'moves + own'); T hover 210 210 >/dev/null; T hover 250 250 >/dev/null
check "and once let go, moves are hidden again" "$([[ "$(T eval 'moves + own')" == "$N" ]] && echo hidden)" "hidden"
check "a page's own made-up move passes" "$(T eval 'made()')" "1"
check "a document written over is still kept from it" "$(T eval 'rewrite(); 1' >/dev/null; T hover 210 210 >/dev/null; T hover 250 250 >/dev/null; T eval 'window.late')" "0"
T goto "$U/mouse.html" >/dev/null; check "the menu offers it back" "$(T ui menus)" "Let This Site Follow the Mouse"
T site localhost mousemoves allow >/dev/null; T reload >/dev/null; sleep 0.5
check "a site allowed sees it" "$([[ "$(seen)" == *'"moves":0'* ]] || echo seen)" "seen"
T site localhost mousemoves unset >/dev/null; T settings set privacy.blockMouseMoves false >/dev/null; T close >/dev/null; T tab "$TAB" >/dev/null

# A newer version to download: said only by a copy that looks for one
check "a copy built from the code never looks" "$(T update --check)" "built from the code"
UP="$(mktemp -d /tmp/toque-up.XXXXXX)"; mkdir -p "$UP/cache"
V() { TOQUE_HOME="$UP" TOQUE_TEST_RELEASES="http://localhost:$P/release$1" "$ROOT/bin/toque" "${@:2}" 2>&1; }
V .new update --check >/dev/null; check "a newer version is said" "$(V .new update)" "99.10 can be downloaded"
V .new open browser://start >/dev/null; check "on the start page" "$(V .new text)" "Toque 99.10 is available"
check "and in the menu" "$(V .new ui menus)" "Get Toque 99.10"
V .new quit >/dev/null; sleep 1; rm "$UP/update.json"
V .small update --check >/dev/null; check "a small release is found by asking" "$(V .small update)" "can be downloaded"
V .small open browser://start >/dev/null; sleep 1; lacks "but not announced on the start page" "$(V .small text)" "is available"
check "nor in the menu" "$(V .small ui menus)" "Check for Updates"
V .small quit >/dev/null; sleep 1; rm "$UP/update.json"
lacks "an older one is not" "$(V .old update --check)" "can be downloaded"; V .old quit >/dev/null; sleep 1
check "an answer that is no version is refused" "$(V .odd update --check)" "did not say"; V .odd quit >/dev/null; rm -rf "$UP"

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
