#!/bin/zsh
# Drives test/drive.html (with a same-site and a cross-site frame) in a scratch instance of the
# build: its own data folder and cookie jar (TOQUE_HOME), never the user's running app. Checks
# locators, native input, frames, waits, the console, the network log, cookies and storage,
# emulation, profiles, extensions, custom drop-downs (test/combo.html), where `new` puts Claude's tabs
# and a quiet relaunch, all without anything coming forward.
# Needs a build (scripts/build.sh). Cleans up after itself, the scratch cookie jar included.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-check.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP
T() { "$ROOT/bin/toque" "$@"; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }
out() { T eval "document.getElementById('out').textContent"; }
free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }

cp test/drive.html test/frame.html test/combo.html test/human.html test/signin-link.html test/signin-get.html test/pin.html test/secret.html test/react.html test/dialog-type.html "$TMP/"
P1=$(free_port); P2=$(free_port); P3=$(free_port)
python3 -m http.server "$P1" --bind 127.0.0.1 -d "$TMP" >/dev/null 2>&1 & S1=$!
python3 -m http.server "$P2" --bind 127.0.0.1 -d "$TMP" >/dev/null 2>&1 & S2=$!
python3 -I test/bounce.py "$P3" >/dev/null 2>&1 & S3=$!
cleanup() {
  T quit >/dev/null 2>&1
  kill $S1 $S2 $S3 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
sleep 0.5
front_before=$(osascript -e 'tell application "System Events" to get name of first application process whose frontmost is true' 2>/dev/null)
URL="http://localhost:$P1/drive.html?frame=$P2"

T open "$URL" >/dev/null || { echo "FAIL  open"; exit 1; }
check "locate" "$(T locate 'role=button')" "3 matches"
# close refuses a flag it does not know, and closes nothing (hopper#2044).
check "close: unknown flag refuses" "$(T close --mine --bogus 2>&1)" "close does not take --bogus; nothing done"
check "close: nothing closed" "$(T where 2>&1)" "localhost"
# eval: an expression's value comes back, braces and its own `return`s or not; statements run as a body.
check "eval expression" "$(T eval '(()=>5)()')" "5"
check "eval block body" "$(T eval "(() => { return 'a'; })()")" "a"
check "eval function" "$(T eval '[1].map(()=>{var a=2; return a+5})[0]')" "7"
check "eval statements" "$(T eval 'const a = 2; return a * 3')" "6"
check "goto is open" "$(T goto "$URL" 2>&1)" "localhost"
T click "text=Go now" >/dev/null
check "click text=" "$(out)" "go-clicked trusted=true"
T click "role=button[name=Another]" --mods cmd,shift >/dev/null
check "click --mods" "$(out)" "meta=true shift=true"
T click "testid=go" --double >/dev/null
check "click --double" "$(out)" "go-dblclicked"
T click "#closer" --right >/dev/null
check "click --right" "$(out)" "context"
check "strict" "$(T click button 2>&1)" "2 elements match button"
T hover "#hover" >/dev/null
check "hover" "$(out)" "hovered trusted=true"
T drag "#knob" "#dst" >/dev/null
check "drag" "$(out)" "knob="
check "drag --html5" "$(T drag '#src' '#dst' --html5)" "dropped"
T type "a@b.c" "label=Email" >/dev/null
T type "x@y.z" "label=Email" --clear >/dev/null
T type "Kq" "placeholder=you@" --keys >/dev/null
check "type --clear --keys" "$(T eval "document.getElementById('email').value")" "x@y.zKq"
T key cmd+a >/dev/null
check "key cmd+a" "$(T eval "[document.activeElement.selectionStart, document.activeElement.selectionEnd].join()")" "0,7"
T key F5 >/dev/null
check "key F5" "$(out)" "key=F5 trusted=true"
check "frames" "$(T frames)" "127.0.0.1:$P2/frame.html"
T click "#inner" --frame 1 >/dev/null
check "click --frame (same site)" "$(out)" "inner-clicked trusted=true"
T click "text=Far button" --frame 2 >/dev/null
check "click --frame (cross site)" "$(T eval "document.getElementById('farout').textContent" --frame 2)" "far-clicked trusted=true"
check "snapshot --frame" "$(T snapshot --frame 127.0.0.1)" 'button "Far button"'
T scroll top >/dev/null
# A native wheel moves the page (no script fallback). The page's own wheel listeners no longer see
# synthetic wheels (WebKit, October 2026; main failed the old check too).
check "scroll (native wheel)" "$(T scroll down 500)" "Scrolled to 0,500."
T scroll top >/dev/null
T eval "return (setTimeout(() => { const b = document.createElement('button'); b.textContent = 'Late one'; document.body.prepend(b); history.pushState({}, '', location.search + '&done'); window.__ready = true; }, 600), 1)" >/dev/null
# A checkbox changes a property, not the DOM: its click is not "nothing changed" (hopper#954).
check "click a checkbox (no false hint)" "$(T click '#agree' 2>&1 | grep -c 'Nothing on the page changed')" "0"
check "click a checkbox (checked)" "$(T eval "String(document.getElementById('agree').checked)")" "true"
check "wait --for" "$(T wait --for 'text=Late one' --timeout 5 2>&1)" "Drive test"
check "wait --url --js --text" "$(T wait --url done --js 'window.__ready === true' --text 'late one' --timeout 3 2>&1)" "Drive test"
check "wait times out" "$(T wait --for '#never' --timeout 1 2>&1)" "timed out"
check "console (page errors)" "$(T console --errors)" "a deliberate page error"
T console on >/dev/null
T click "#go" >/dev/null
check "console on" "$(T console)" 'go was clicked {"n":1}'
check "network needs the setting" "$(T network 2>&1)" "developer setting"
T settings set developer.network true >/dev/null
sleep 0.5
T reload >/dev/null
T wait --idle >/dev/null
check "network" "$(T network --filter frame.html)" "GET   document"
check "cookies" "$(T cookies)" "drivetest=(3 chars)"
T cookies set flavour mint >/dev/null
check "cookies set" "$(T eval document.cookie)" "flavour=mint"
check "cookies clear refuses" "$(T cookies clear 2>&1)" "never on the user's own"
check "storage" "$(T storage get drive)" "stored"
# duplicate: the copy starts with the source's sessionStorage, has no opener, and is on its own after.
src=$(T tabs --json | python3 -c 'import json,sys; print([t["id"] for t in json.load(sys.stdin) if t.get("target")][0])' 2>/dev/null)
T eval "sessionStorage.setItem('signin', 'abc'); 1" >/dev/null
T duplicate --note "duplicate check" >/dev/null || echo "FAIL  duplicate"
check "duplicate: sessionStorage copied" "$(T eval "sessionStorage.getItem('signin')")" "abc"
check "duplicate: no opener" "$(T eval 'String(window.opener)')" "null"
T eval "sessionStorage.setItem('signin', 'changed'); 1" >/dev/null
check "duplicate: source untouched" "$(T eval "sessionStorage.getItem('signin')" --tab "$src")" "abc"
T close >/dev/null
T tab "$src" >/dev/null
T state save "$TMP/state.json" >/dev/null
check "state save 0600" "$(stat -f %Lp "$TMP/state.json")" "600"
check "emulate" "$(T emulate --viewport 800x600 --appearance dark)" "viewport 800x600  scale 2  dark"
T shot "$TMP/full.png" --full >/dev/null
check "shot --full" "$(sips -g pixelHeight "$TMP/full.png" | tail -1 | awk '{print ($2 > 3000) ? "tall" : $2}')" "tall"
T shot "$TMP/el.png" --el "#knob" >/dev/null
check "shot --el" "$(sips -g pixelWidth "$TMP/el.png" | tail -1)" "pixelWidth: 40"
T emulate --reset >/dev/null
TARGET=$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')

T new "$URL" --profile check >/dev/null
check "profile: own jar" "$(T cookies)" "drivetest=(3 chars)"
T state load "$TMP/state.json" >/dev/null
check "state load" "$(T cookies)" "flavour=(4 chars)"
check "cookies clear (profile)" "$(T cookies clear)" "Removed"
T close >/dev/null
check "profiles remove" "$(T profiles remove check --apply)" "Deleted profile check"
T tab "$TARGET" >/dev/null

# `--human`: the same commands done gradually, still trusted events.
T open "$URL" >/dev/null
T hover "#hover" --human >/dev/null
check "hover --human" "$(out)" "hovered trusted=true"
T click "testid=go" --double --human >/dev/null
check "click --double --human" "$(out)" "go-dblclicked"
T click "role=button[name=Another]" --mods cmd,shift --human >/dev/null
check "click --mods --human" "$(out)" "meta=true shift=true"
T click "#inner" --frame 1 --human >/dev/null
check "click --frame --human" "$(out)" "inner-clicked trusted=true"
T drag "#knob" "#dst" --human >/dev/null
check "drag --human" "$(out)" "knob="
T open "http://localhost:$P1/human.html" >/dev/null
T click "#far" --human >/dev/null
human=$(T eval 'JSON.stringify(__summary())')
check "human click: reached, trusted" "$human" '"click":"far","trusted":true,"inside":true,"centre":false'
check "human click: trusted moves" "$human" '"movesTrusted":true'
check "human click: held 50-150 ms" "$(T eval '__summary().held >= 50 && __summary().held <= 160')" "1"
check "human click: no jumps" "$(T eval '__summary().moves > 15 && __summary().jump < 60')" "1"
T click "#low" --human >/dev/null
check "human click: scrolled to by wheel" "$(T eval 'JSON.stringify(__summary())')" '"click":"low","trusted":true,"inside":true'
T scroll top >/dev/null
T eval '__log.keys = []; 1' >/dev/null
T type 'Hi! A@b 1' "#box" --human >/dev/null
check "human type: text" "$(T eval "document.getElementById('box').value")" "Hi! A@b 1"
check "human type: codes, Shift, uneven" "$(T eval 'JSON.stringify(__keys())')" '{"codes":"KeyH KeyI Digit1 Space KeyA Digit2 KeyB Space Digit1","shifts":"down up down up down up","even":false,"trusted":true}'
T type 'New' "#box" --clear --human >/dev/null
check "human type --clear" "$(T eval "document.getElementById('box').value")" "New"
T eval '__log.scrolls = 0; 1' >/dev/null
check "human scroll: native" "$(T scroll down 1200 --human)" "Scrolled to 0,1200."
check "human scroll: many events" "$(T eval '__log.scrolls > 10')" "1"
T settings set drive.human true >/dev/null
T eval '__log.downs = []; __log.ups = []; 1' >/dev/null
T click "#near" --no-human >/dev/null
check "--no-human wins over drive.human" "$(T eval '__summary().centre')" "1"
T settings set drive.human false >/dev/null
T open "$URL" >/dev/null

T ext add mark "document.body.insertAdjacentHTML('afterbegin', '<p id=extmark>x</p>')" --match localhost >/dev/null
T ext add count "return document.querySelectorAll('button').length + ':' + args.join('|')" --command >/dev/null
T reload >/dev/null
check "ext (page script)" "$(T eval "!!document.getElementById('extmark')")" "1"
check "ext run" "$(T ext run count a b)" ":a|b"
T ext off mark >/dev/null; T ext off count >/dev/null; T reload >/dev/null
check "ext off: kept, not run" "$(T ext | grep -c 'off ·') $(T eval "!!document.getElementById('extmark')") $(T ext run count 2>&1)" "2 0 toque: count is off"
T ext on mark >/dev/null; T ext on count >/dev/null; T reload >/dev/null
check "ext on again, the file as it was" "$(T eval "!!document.getElementById('extmark')") $(T ext run count a) $(grep -c '@off' "$TOQUE_HOME/extensions/mark.js")" ":a 0"
T ext remove mark >/dev/null; T ext remove count >/dev/null
# Safari's own extras, in the core: all of them, the plain kind, or none
SAF="[typeof window.safari, typeof ApplePaySession, /native code/.test(String(window.ApplePaySession)), typeof window.safari === 'object' && window.safari.pushNotification.permission('a').permission].join(' ')"
check "Safari's extras" "$(T eval "$SAF")" "object function true default"
T site localhost safari plain >/dev/null; T reload >/dev/null; check "Safari's extras, plain" "$(T eval "$SAF")" "object function false default"
T site localhost safari off >/dev/null; T reload >/dev/null; check "Safari's extras, off, and Toque's own name" "$(T eval "typeof window.safari + ' ' + / Safari\\/605.1.15 Toque\\/[0-9.]+$/.test(navigator.userAgent)")" "undefined true"
T site localhost safari unset >/dev/null; T settings set privacy.looksLike toque >/dev/null; T reload >/dev/null
check "privacy.looksLike toque: every site" "$(T eval "typeof window.safari + ' ' + /Toque/.test(navigator.userAgent)")" "undefined true"
T site localhost safari full >/dev/null; T reload >/dev/null; check "but Safari where a site says so" "$(T eval "typeof window.safari + ' ' + /Toque/.test(navigator.userAgent)")" "object false"
T settings unset privacy.looksLike >/dev/null
T site localhost safari unset >/dev/null; T reload >/dev/null

# Custom drop-downs (React style: divs with role=combobox, pop-ups drawn on the next animation
# frame) in a window of Claude's own, which becomes a ghost when acted on so the page draws.
CURL="http://localhost:$P1/combo.html"
T new "$CURL" --note combo >/dev/null
COMBO=$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
alone() { T ui state --json | python3 -c 'import json,sys; d=json.load(sys.stdin); ids=[int(x) for x in sys.argv[1:]]; ws=[w for w in d["windows"] if any(t["id"] in ids for t in w["tabs"])]; print("alone" if len(ws)==len(ids) and all(len(w["tabs"])==1 and not w["visible"] for w in ws) else ws)' "$@"; }
check "new: a hidden window of its own" "$(alone $TARGET $COMBO)" "alone"
check "ghost right after new" "$(T ghost)" "Ghost: on screen"
check "ghost: frames run" "$(T eval "await new Promise(r => { setTimeout(() => r('stalled'), 1000); requestAnimationFrame(() => r('ran ' + document.visibilityState)); })")" "ran visible"
T ghost off >/dev/null
# Since hopper#902 a window becomes a ghost when acted on only where the site says so.
T site localhost ghost act >/dev/null
T click "#time" >/dev/null
check "click opens a combobox" "$(T eval "document.querySelectorAll('[role=option]').length")" "24"
T click 'text="2:30"' >/dev/null
check "click an option" "$(T eval "document.getElementById('out').textContent")" "time=2:30"
check "acting makes a ghost, still alone" "$(alone $TARGET $COMBO; T ui state --json | python3 -c 'import json,sys; print([w["ghost"] for w in json.load(sys.stdin)["windows"] if any(t["id"] == '"$COMBO"' for t in w["tabs"])])')" "[True]"
check "type into a combobox's own field" "$(T type Lond "#zone" --clear)" "typed into input"
T key Enter >/dev/null
check "type --clear (wrapper div)" "$(T eval "document.getElementById('out').textContent")" "zone=Europe/London"
check "type into a non-text combobox" "$(T type 1 "#ampm")" "as keys"
T snapshot >/dev/null
check "fill a combobox by number" "$(T fill 4=PM)" 'combobox "am or pm": PM'
check "fill a date picker (turns the month)" "$(T fill When=12/02/2026)" "12/02/2026"
check "fill a combobox's search box" "$(T fill 'Time zone=Stockholm')" "Europe/Stockholm"
check "fill: the page saw real clicks" "$(T eval "document.getElementById('out').textContent")" "zone=Europe/London ampm=PM date=12/02/2026 zone=Europe/Stockholm"
check "fill: no option" "$(T fill 4=Noon 2>&1)" "no option Noon; options: AM, PM"
# choose says when a choice did not take, or went to a menu hidden under a drawn one (hopper#1789).
check "choose: the page put it back" "$(T choose '#stubborn' North 2>&1)" "the page put the menu back"
check "choose: hidden menu" "$(T choose '#hiddenmenu' 'Main Hall' 2>&1)" "in a hidden menu"
check "choose: a drawn drop-down" "$(T choose '#drawn' 'Main Hall' 2>&1)" "custom drop-down"
T site localhost ghost unset >/dev/null
# Each session has its own target: another session's `new` and `tab` leave this one's alone.
CLAUDE_CODE_SESSION_ID=drive-check-other T new "$CURL" >/dev/null
CLAUDE_CODE_SESSION_ID=drive-check-other T tab "$TARGET" >/dev/null
check "targets per session" "$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')" "$COMBO"
T open "$CURL" --new >/dev/null
OPENED=$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
check "open --new: a hidden window of its own" "$(alone $TARGET $COMBO $OPENED)" "alone"
T close >/dev/null; T close "$COMBO" >/dev/null
CLAUDE_CODE_SESSION_ID=drive-check-other T close --mine --this-session >/dev/null
T tab "$TARGET" >/dev/null

# The History menu lists the user's own recent pages, newest first, never Claude's (23 December 2026).
sqlite3 "$TOQUE_HOME/browser.sqlite" "UPDATE visits SET actor = 'user' WHERE page_id = (SELECT id FROM pages WHERE url = '$CURL')"
check "history menu: the user's pages, not Claude's" "$(T ui state --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["historyMenu"])')" "['$CURL']"

# Menus say what a toggle will do, dim what does not apply, and list bookmarks; page zoom has a default,
# a site's own wins; old history goes by age; per-site settings show in Settings (23 December 2026).
menu() { T ui menus --json | python3 -c 'import json,sys; print([(r["title"], r.get("enabled")) for r in json.load(sys.stdin) if r.get("id") == sys.argv[1]])' "$1"; }
T new "$CURL" >/dev/null
check "menu: pin" "$(menu tab.pin)" "('Pin Tab', True)"
check "menu: back is dimmed" "$(menu history.back)" "('Back', False)"
T open "$CURL?second" >/dev/null
check "menu: back once there is one" "$(menu history.back)" "('Back', True)"
check "menu: video is dimmed without one" "$(menu video.pip)" "Picture in Picture"
check "ui run: refuses what does not apply" "$(T ui run history.forward 2>&1)" "does not apply to this tab now"
T bookmarks add "$CURL" --title "Menu bookmark" --as user >/dev/null
check "menu: bookmarks" "$(T ui menus)" "Menu bookmark"
T settings set page.zoom 120 >/dev/null
check "zoom: the default" "$(T zoom)" "120%"
T site localhost zoom 80 >/dev/null
check "zoom: the site's own wins" "$(T zoom)" "80%"
T site localhost zoom unset >/dev/null; T settings unset page.zoom >/dev/null
check "zoom: back to 100" "$(T zoom)" "100%"
sqlite3 "$TOQUE_HOME/browser.sqlite" "INSERT INTO visits(page_id, at, actor) SELECT id, strftime('%s','now') - 40*86400, 'user' FROM pages WHERE url = '$CURL'"
check "history: older than" "$(T history forget --older-than 30 --apply)" "Deleted 1 visits"
T site localhost version mobile >/dev/null; T reload >/dev/null
check "mobile version: the site is told so" "$(T eval navigator.userAgent)" "(iPhone; CPU iPhone OS"
check "mobile version: the menu offers the desktop one" "$(T ui menus)" "Show the Desktop Version of This Site"
T ui run mobile.toggle >/dev/null; T wait >/dev/null
check "mobile version: and back" "$(T eval navigator.userAgent)" "(Macintosh;"
# A page with a frame, on a site with a user agent or autoplay of its own: once ended the app. Both requests carry it.
FP=$(free_port)
python3 -c 'import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ua = self.headers["User-Agent"].encode()
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers()
        self.wfile.write(b"<p>" + ua + b"</p>" + (b"<iframe src=/in></iframe>" if self.path == "/" else b""))
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' "$FP" & FS=$!
sleep 0.5
framed() { T open "http://localhost:$FP/" >/dev/null; T eval "new Promise(r => { const f = document.querySelector('iframe'), go = () => r(document.querySelector('p').textContent + ' | ' + f.contentDocument.querySelector('p').textContent); f.contentDocument?.querySelector('p') ? go() : f.onload = go })"; }
T site localhost autoplay click >/dev/null; T site localhost useragent Made/1.0 >/dev/null
check "a frame on a site with its own user agent" "$(framed)" "Made/1.0 | Made/1.0"
T site localhost useragent unset >/dev/null; T site localhost version mobile >/dev/null
check "a frame on a site's mobile version" "$(framed | grep -o 'iPhone;' | wc -l | tr -d ' ')" "2"
T site localhost version unset >/dev/null; T site localhost autoplay unset >/dev/null; kill $FS
T open "$CURL" >/dev/null
T site example.com camera allow >/dev/null
T open "browser://settings#Websites" >/dev/null; T wait --for "text=example.com" >/dev/null
check "settings: a site's own" "$(T text)" "example.com"
check "settings: the default browser only from its window" "$(T eval "call('default browser').then(() => 'set', (e) => e.message)")" "only in the Settings window"
# Removing one site's data takes its cookies and storage and leaves another site's (this instance's own store).
T open "http://127.0.0.1:$P2/combo.html" >/dev/null; T eval "document.cookie = 'keep=1;max-age=9999'; localStorage.keep = 1" >/dev/null
T open "$CURL" >/dev/null; T eval "document.cookie = 'gone=1;max-age=9999'; localStorage.gone = 1" >/dev/null; sleep 0.5
T open "browser://settings#Websites" >/dev/null; sleep 0.7
T click '[data-act=sure][data-value=localhost]' >/dev/null; T click '[data-act=remove][data-value=localhost]' >/dev/null; sleep 1
check "settings: remove a site's data" "$(T cookies --host localhost)" "No cookies."
check "settings: another site keeps its own" "$(T cookies --host 127.0.0.1)" "keep="
T open "browser://guide" >/dev/null; sleep 0.4
check "guide" "$(T text)" "The basics"
T close >/dev/null

# A site that puts its tracking parameter back each time still opens, and a link that opens a new
# tab only to download leaves no empty tab behind (hopper#2079; 23 December 2026).
T new "http://localhost:$P3/tracked" >/dev/null
check "clean links: no endless loop" "$(T text)" "landed"
T close >/dev/null
T new "http://localhost:$P3/" --downloads "$TMP/got" >/dev/null
before=$(T tabs --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')
T click '#get' >/dev/null; sleep 1.5
check "a new tab that only downloads closes" "$(T tabs --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" "$before"
check "its file is in the tab's folder" "$(ls "$TMP/got" 2>&1)" "made-up.zip"
T close >/dev/null; T tab "$TARGET" >/dev/null

# A waiting confirm makes macOS cancel a quit: quit and relaunch name it instead (hopper#923).
T eval "setTimeout(() => confirm('Hold the quit?'), 10); 1" >/dev/null
sleep 0.5
check "quit refuses while a dialog waits" "$(T quit 2>&1)" "confirm \"Hold the quit?\""
check "relaunch refuses while a dialog waits" "$(T relaunch 2>&1)" "dialog accept|dismiss --tab"
T dialog accept >/dev/null

# toque signin's own fill-and-submit script (SignIn.swift) on a form whose sign-in is a script link,
# not a submit button: it must click "Log In" after the fields, not post the bare form (hopper#2027).
SIGNJS=$(sed -n '/^let secretFieldsJS = #"""/,/^"""#/p' Sources/ToqueApp/Logins/SignIn.swift | grep -v '"""'; sed -n '/^let idFieldJS = #"""/,/^"""#/p' Sources/ToqueApp/Logins/IdentityFill.swift | grep -v '"""'; sed -n '/^let loginFormJS = .*#"""/,/^"""#/p;/^let putJS = #"""/,/^"""#/p;/^let fillJS = .*#"""/,/^"""#/p' Sources/ToqueApp/Logins/SignIn.swift | grep -v '"""')
T new "http://localhost:$P1/signin-link.html" >/dev/null
T eval "const user = 'someone', pass = '', submit = true;
$SIGNJS" >/dev/null
check "signin: clicks the sign-in link" "$(out)" "login-link"
# The same script on a form with no method (test/signin-get.html): the browser's own
# sending of it is a GET with the password in the address, so it must never happen, whatever the
# page handles; the page's button is clicked instead, and the message says what was done (hopper#2213).
for mode in click-prevents click-only submit-handler bare; do
  T goto "http://localhost:$P1/signin-get.html?m=$mode#$mode" >/dev/null
  said=$(T eval "const user = 'someone@example.org', pass = 'made-up-secret', submit = true;
$SIGNJS" 2>&1)
  sleep 0.6
  where=$(T tabs --json 2>/dev/null | python3 -c 'import json,sys; print(" ".join(t.get("url","") for t in json.load(sys.stdin)))')
  if [[ "$where" == *"password="* ]]; then echo "FAIL  signin-get $mode: the password went into the address"; fails=$((fails + 1)); else echo "ok    signin-get $mode: the password is not in the address"; fi
  case $mode in
    click-prevents) check "signin-get $mode: the page's button signed in" "$(out)" "clicked";;
    click-only)     check "signin-get $mode: the page's button signed in" "$(out)" "clicked"
                    check "signin-get $mode: says the form was not sent" "$said" "the form itself was not sent";;
    submit-handler) check "signin-get $mode: the form's own handler signed in, once" "[$(out)]" "[submitted]";;
    bare)           check "signin-get $mode: says the form was not sent" "$said" "the form itself was not sent";;
  esac
done
T close >/dev/null; T tab "$TARGET" >/dev/null

# toque pin's own fill script (PIN.swift), in the app's script world, with a made-up PIN: six
# one-digit boxes that move on at each input, and a single PIN field (hopper#2078). Afterwards the
# boxes are masked in snapshot, and eval and shot refuse, as for a filled password.
PINJS=$(sed -n '/^let secretFieldsJS = #"""/,/^"""#/p' Sources/ToqueApp/Logins/SignIn.swift | grep -v '"""'; sed -n '/^let pinJS = #"""/,/^"""#/p' Sources/ToqueApp/Logins/PIN.swift | grep -v '"""')
check "pin: only on https" "$(T pin 2>&1)" "only on an https page"
T new "http://localhost:$P1/pin.html" >/dev/null
check "pin: wrong length fills nothing" "$(T eval --isolated "$PINJS
return fillPIN('1234');")" "does not fit"
check "pin: six boxes" "$(T eval --isolated "$PINJS
return fillPIN('135792');")" "Filled the PIN (6 boxes); not sent"
check "pin: the page's handlers got each digit" "$(T text)" "received 135792 keys 135792 focus 5"
check "pin: not submitted" "$(T text)" "received"
check "pin: masked in snapshot" "$(T snapshot | grep -c 'value=•••')" "6"
check "pin: eval refuses" "$(T eval 1 2>&1)" "is filled in on this page"
check "pin: shot refuses" "$(T shot "$TMP/pin.png" 2>&1)" "a PIN is filled in"
T close >/dev/null
T new "http://localhost:$P1/pin.html?single" >/dev/null
check "pin: single field" "$(T eval --isolated "$PINJS
return fillPIN('2468');")" "Filled the PIN; not sent"
check "pin: single field's handlers" "$(T text)" "received 2468 keys 2468"
T close >/dev/null; T tab "$TARGET" >/dev/null

# Callers that connect and give up at once never stop the control socket answering (hopper#1987).
python3 -c 'import socket, sys
for _ in range(300):
    s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.close()' "$TOQUE_HOME/control.sock" 2>/dev/null
check "socket: still answers after callers give up" "$(T where 2>&1)" "localhost"

# history forget leaves nothing of the address in the database files, the write-ahead log included (hopper#2219).
T new "http://localhost:$P1/frame.html?forget-me-2219" >/dev/null; sleep 1; T close >/dev/null; T tab "$TARGET" >/dev/null
check "forget: the visit was kept" "$(LC_ALL=C grep -c forget-me-2219 "$TOQUE_HOME"/browser.sqlite* | awk -F: '{ s += $2 } END { print (s > 0 ? "found" : "none") }')" "found"
T history forget "http://localhost:$P1/frame.html?forget-me-2219" --apply >/dev/null
check "forget: gone from the files" "$(LC_ALL=C grep -c forget-me-2219 "$TOQUE_HOME"/browser.sqlite* | awk -F: '{ s += $2 } END { print (s > 0 ? "found" : "none") }')" "none"

# A server that cannot be found: open says so, and whether the Mac's own lookup fails too (hopper#2299).
T new >/dev/null
NOHOST=$(T open "http://no-such-host-2299.invalid/" 2>&1)
check "lookup: open says it failed" "$NOHOST" "could not open http://no-such-host-2299.invalid/"
check "lookup: names the Mac's lookup" "$NOHOST" "This Mac cannot look up no-such-host-2299.invalid"
T close >/dev/null; T tab "$TARGET" >/dev/null

# type into an element that went away, or with the focus somewhere else, types nothing (hopper#2179).
T new "http://localhost:$P1/dialog-type.html" >/dev/null
check "type: dialog closed under the click" "$(T type abc '#code' 2>&1)" "is no longer on the page"
check "type: focus elsewhere" "$(T type abc '#hint' 2>&1)" "the focus is on button#opener"
check "type: a field whose picker took the focus" "$(T type 'Dec 1, 2026' '#date')" "typed into input"
check "type: the field has it" "$(T eval "document.getElementById('date').value")" "Dec 1, 2026"
check "type: no keys reached the page" "$(T eval "document.getElementById('keys').textContent === 'keys:' ? 'none' : 'leaked'")" "none"
check "type: still types into a field" "$(T eval "document.body.insertAdjacentHTML('beforeend', '<input id=late>'); 1" >/dev/null; T type ok '#late')" "typed into input"
T close >/dev/null; T tab "$TARGET" >/dev/null

# Keys and secrets in ordinary text fields: masked in snapshot, and eval refuses (hopper#2222).
T new "http://localhost:$P1/secret.html" >/dev/null
SNAP=$(T snapshot)
check "secret: three masked" "$(print -r -- "$SNAP" | grep -c 'masked: a key or secret')" "3"
check "secret: no value leaks" "$(print -r -- "$SNAP" | grep -c -E 'tok-made-up|made-up-secret|Zx81Lq')" "0"
check "secret: ordinary fields shown" "$(print -r -- "$SNAP" | grep -c -E 'Example Person|example.org/s/|123456')" "3"
check "secret: eval refuses" "$(T eval 1 2>&1)" "shows a key or secret"
T goto "http://localhost:$P1/secret.html?plain" >/dev/null
check "secret: eval works without one" "$(T eval 1+1 2>&1)" "2"
T close >/dev/null; T tab "$TARGET" >/dev/null

# Actions say what they changed and wait only as long as it takes; reading a page without a picture.
T new "http://localhost:$P1/react.html" >/dev/null
N1=$(T snapshot | grep -o '\[[0-9]*\] text "Name"')
OUT=$(T click 'text=Toggle')
check "react: a click says what appeared" "$OUT" 'button "Inner"'
check "react: and counts it" "$OUT" "Changed: 1 added, 0 removed"
check "react: numbers stay with their elements" "$(T snapshot)" "$N1"
check "react: --quiet" "$(T click 'text=Toggle' --quiet | grep -c Changed)" "0"
check "react: a change that comes late" "$(T click 'text=Later')" "arrived"
check "react: a change behind a request" "$(T click 'text=Fetch')" "fetched"
check "react: typing" "$(T type Bo '#name' --clear)" 'value="Bo"'
T click 'text=Toggle' --quiet >/dev/null
check "react: a click by number after a change" "$(T click "${${N1#\[}%%\]*}" --quiet && T eval document.activeElement.id)" "name"
check "url" "$(T url)" "/react.html"
MAP=$(T map)
check "map: landmarks" "$MAP" 'nav “Site”'
check "map: columns" "$(print -r -- "$MAP" | grep -c 'column “')" "2"
check "map: a list" "$MAP" "5 × li"
check "map: a table" "$MAP" "2 rows, columns: City | Rain"
check "map: its selectors work" "$(T locate "css=$(print -r -- "$MAP" | grep '5 × li' | sed -E 's/.*×[0-9]+  (.*)  \(5 .*/\1/')" --fields text)" "alpha beta"
check "map: something over the page" "$(T eval "document.body.insertAdjacentHTML('beforeend', '<div id=cover role=dialog aria-label=Ask style=\"position:fixed;inset:0;background:white\">Accept?</div>'); 1" >/dev/null; T map)" "COVERS THE PAGE"
T eval "document.getElementById('cover').remove(); 1" >/dev/null
check "code: lists the sources" "$(T code)" "courseId, term"
check "code: finds words" "$(T code needle-4417)" "uniqueMarker"
check "code: a pattern, one kind" "$(T code '/"courseId": \d+/' --only data)" "(1 match)"
check "code: nothing" "$(T code no-such-word-here)" "Nothing in the page"
check "locate --fields" "$(T locate 'css=nav a' --fields text,href | tr '\t' ' ')" "One http://localhost:$P1/react.html#one"
SEC=$(T read --section "First part")
check "read --section: to the next of its level" "$(print -r -- "$SEC" | grep -c 'Still the first part')$(print -r -- "$SEC" | grep -c 'second part')" "10"
check "read --section: says what there is" "$(T read --section Nowhere 2>&1)" "Second part"
check "text --within" "$(T text --within 'css=.items' | tr '\n' ' ')" "alpha beta gamma"
# The dark library comes only when a page is to be dark, then and there.
T settings set dark.mode off >/dev/null; T reload >/dev/null
check "dark: off" "$(T eval "document.documentElement.hasAttribute('data-darkreader-scheme')")" "0"
T settings set dark.mode on >/dev/null
for _ in {1..40}; do [[ "$(T eval "document.documentElement.hasAttribute('data-darkreader-scheme')")" == 1 ]] && break; sleep 0.05; done
check "dark: turned on in an open page" "$(T eval "document.documentElement.hasAttribute('data-darkreader-scheme')")" "1"
T goto "http://localhost:$P1/drive.html" >/dev/null
check "dark: from the start in the next" "$(T eval "document.documentElement.hasAttribute('data-darkreader-scheme')")" "1"
T settings unset dark.mode >/dev/null
T goto "http://localhost:$P1/react.html?pw" >/dev/null
check "code: no password" "$(T code made-up-word --only html)" "Nothing in the page"
check "source: no password" "$(T source | grep -c 'value="made-up-word"')" "0"
check "locate --fields: no password" "$(T locate '#pw' --fields value)" "•••"
T close >/dev/null; T tab "$TARGET" >/dev/null

T scroll down 900 >/dev/null
# Fields typed and chosen in come back after a relaunch (hopper#901).
T eval "document.getElementById('email').value = 'kept@example.org'; document.getElementById('agree').checked = true; sessionStorage.setItem('signin', 'kept-2611'); 1" >/dev/null
T relaunch >/dev/null || echo "FAIL  relaunch"
sleep 1
check "relaunch: target and scroll" "$(T eval scrollY)" "900"
check "relaunch: form fields" "$(T eval "document.getElementById('email').value + ' ' + document.getElementById('agree').checked")" "kept@example.org true"
check "relaunch: sessionStorage (hopper#611)" "$(T eval "sessionStorage.getItem('signin')")" "kept-2611"
check "relaunch: hidden" "$(T ui state --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print("active" if d["active"] else "inactive")')" "inactive"
# A file for another Toque: only what is missing goes in, and nothing about signing in goes out.
C() { TOQUE_HOME="$TMP/other" "$ROOT/bin/toque" "$@" 2>&1; }
C bookmarks add https://carried.example/ --title Carried --tags one,two >/dev/null; C site carried.example dark on >/dev/null
C settings set session.keepAlive '["https://secret.example/"]' >/dev/null; C carry export "$TMP/x.toquecarry" >/dev/null
check "carry: a preview changes nothing" "$(T carry import "$TMP/x.toquecarry"; T bookmarks | grep -c Carried)" "add --apply.
0"
check "carry: brought in, once" "$(T carry import "$TMP/x.toquecarry" --apply; T carry import "$TMP/x.toquecarry" --apply)" "1 bookmark, 1 site setting.
Brought in nothing new."
check "carry: nothing about signing in" "$(grep -c 'secret.example' "$TMP/x.toquecarry")" "0"
# Tab ids survive a relaunch, and a tab made after it never takes an old one's id (hopper#964).
check "relaunch: tab ids kept" "$(T where --tab "$TARGET" 2>&1)" "drive.html"
check "relaunch: new ids are new" "$(T new about:blank --json | python3 -c 'import json,sys; print("new" if json.load(sys.stdin)["tab"] > int(sys.argv[1]) else "reused")' "$TARGET")" "new"
T close >/dev/null; T tab "$TARGET" >/dev/null
# A relaunch whose new run never starts: the next plain start puts the windows back (hopper#2283).
python3 -c 'import json, socket, sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
s.sendall((json.dumps({"cmd": "relaunch", "args": [], "positional": [], "options": {}, "flags": []}) + "\n").encode()); s.recv(65536)' "$TOQUE_HOME/control.sock"
for _ in {1..50}; do [[ -S "$TOQUE_HOME/control.sock" ]] || break; sleep 0.2; done; sleep 1
check "unfinished relaunch: a plain start restores" "$(T where --tab "$TARGET" 2>&1)" "drive.html"
front_after=$(osascript -e 'tell application "System Events" to get name of first application process whose frontmost is true' 2>/dev/null)
check "focus" "$front_after" "$front_before"

(( fails == 0 )) && echo "drive-check: all passed" || { echo "drive-check: $fails failed"; exit 1; }
