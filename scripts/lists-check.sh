#!/bin/zsh
# Switching a kind of blocking off and on (blocking.annoyances, blocking.paywalls) while the browser
# runs, and site lists (docs/SITE-LISTS.md): adding one, what each action does, what is refused. All made up, in a
# scratch instance of the build. Nothing is downloaded. Cleans up after itself.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-lists.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP TOQUE_CACHE
T() { "$ROOT/bin/toque" "$@" 2>&1; }
fails=0
check() { if [[ "$2" == "$3" ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '${2:0:300}'"; fails=$((fails + 1)); fi; }
mkdir -p "$TMP/www" "$TOQUE_HOME/cache/lists"
# A made-up copy of every list, fresh, so none is fetched. The rules are ones the in-page half runs, and
# one of WebKit's kind, without which Toque takes the lists for missing.
for id in $(sed -n 's/^ *List(id: "\([^"]*\)".*/\1/p' Sources/BrowserCore/Blocking/Blocklists.swift); do
  echo '! made up' > "$TOQUE_HOME/cache/lists/$id.txt"
done
echo '||ads.invalid^' >> "$TOQUE_HOME/cache/lists/ublock.txt"
echo 'localhost#$#.ad { display: none !important; }' >> "$TOQUE_HOME/cache/lists/ublock.txt"
echo 'localhost#$#.banner { display: none !important; }' >> "$TOQUE_HOME/cache/lists/ublock-cookies.txt"
# A site list stops one request, and the page takes its wall away when it is stopped.
print -r -- 'name: Made-up papers
group: paywalls
# a comment
everywhere
  block request /made-up/meter/execute
' > "$TMP/papers.txt"
echo '<title>News</title><p class=ad>ad</p><p class=banner>banner</p><p class=wall>wall</p><p class=story>story</p>
<script>window.asked = fetch("/made-up/meter/execute").catch(() => document.querySelector(".wall").remove())</script>' > "$TMP/www/index.html"
# One of each action, on a page of its own whose inline scripts are stopped.
print -r -- 'name: Made-up tools
localhost
  block script /gate/one.js
  allow script /gate/two.js
  hide p.hid
  remove p.gone
  style p.styled { opacity: 0.5; height: auto }
  drop class blur dim from p.classes
  drop attribute hidden from p[hidden]
  forget cookies visits seen*
  forget storage count
  set made.up.locked to false
  stop inline scripts at /tools*
localhost
  stop inline scripts at ~^/not-this-one\d+
' > "$TMP/tools.txt"
mkdir -p "$TMP/www/gate"; echo 'window.one = 1' > "$TMP/www/gate/one.js"; echo 'window.two = 1' > "$TMP/www/gate/two.js"; echo 'window.file = 1; window.made = { up: { locked: true } }' > "$TMP/www/file.js"
echo '||localhost^*/gate/two.js$script' >> "$TOQUE_HOME/cache/lists/ublock.txt"; echo '@@/gate/one.js$script' >> "$TOQUE_HOME/cache/lists/ublock.txt"
echo '<!doctype html><title>Tools</title><script>window.inline = 1</script><script src=file.js></script><script src=gate/one.js></script><script src=gate/two.js></script>
<p class=hid>x</p><p class=gone>x</p><p class=styled>x</p><p class="classes blur dim kept">x</p><p hidden class=shown>x</p><button onclick="window.clicked = 1">x</button>' > "$TMP/www/tools.html"
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server "$P" --bind 127.0.0.1 --directory "$TMP/www" >/dev/null 2>&1 & S=$!
cleanup() {
  T quit >/dev/null
  kill $S 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
T lists update >/dev/null
T lists add "$TMP/papers.txt" >/dev/null
T settings set dark.mode off >/dev/null
T new "http://localhost:$P/" >/dev/null
# What shows, once it is as wanted or after ten seconds (the lists change in the background).
shows() { local got; for i in {1..20}; do T reload >/dev/null; got=$(T eval 'await window.asked; return [...document.querySelectorAll("p")].filter(e => getComputedStyle(e).display != "none").map(e => e.className).join(" ")'); [[ $got == "$1" ]] && break; sleep 0.5; done; print -r -- "$got"; }
check "all blocked by default" "$(shows story)" "story"
T settings set blocking.paywalls false >/dev/null
check "paywalls off: only they show" "$(shows 'wall story')" "wall story"
T site localhost paywalls on >/dev/null
check "paywalls off, but on for this site" "$(shows story)" "story"
T site localhost paywalls unset >/dev/null; T settings set blocking.paywalls true >/dev/null; T site localhost paywalls off >/dev/null
check "paywalls on, but off for this site" "$(shows 'wall story')" "wall story"
T site localhost paywalls unset >/dev/null
check "and as the setting says again" "$(shows story)" "story"
T settings set blocking.paywalls false >/dev/null
T settings set blocking.annoyances false >/dev/null
check "cookie banners off too" "$(shows 'banner wall story')" "banner wall story"
T settings set blocking.paywalls true >/dev/null
check "paywalls on again" "$(shows 'banner story')" "banner story"
T settings unset blocking.annoyances >/dev/null
check "all on again" "$(shows story)" "story"

# What each action of a site list does
check "lists add says what a list does" "$(T lists add "$TMP/tools.txt")" "Added Made-up tools, for 1 site: 2 drop, 2 forget, 2 stop, 1 allow, 1 block, 1 hide, 1 remove, 1 set, 1 style. Pages pick it up on their next load."
T open "http://localhost:$P/file.js" >/dev/null
T eval 'document.cookie = "visits=3; path=/"; document.cookie = "seen_today=3; path=/"; document.cookie = "kept=1; path=/"; localStorage.count = 1; localStorage.kept = 1' >/dev/null
look() { T eval 'const s = (q) => getComputedStyle(document.querySelector(q)), w = window; document.querySelector("button").click(); return [w.one ?? 0, w.two ?? 0, w.file ?? 0, w.inline ?? 0, w.clicked ?? 0, s(".hid").display, document.querySelectorAll(".gone").length, s(".styled").opacity, document.querySelector(".classes").className, s(".shown").display, document.cookie, Object.keys(localStorage).join(), w.made?.up.locked].join(" | ")' | tail -1; }
want="0 | 1 | 1 | 0 | 0 | none | 0 | 0.5 | classes kept | block | kept=1 | kept | false"
for i in {1..20}; do T open "http://localhost:$P/tools.html" >/dev/null; got="$(look)"; [[ $got == "$want" ]] && break; sleep 0.5; done
check "a site list's actions" "$got" "$want"
check "toque lists shows it" "$(T lists | grep -c '^Made-up tools')" "1"
T lists remove tools >/dev/null
check "and it comes off" "$(T lists | grep -c '^Made-up tools')" "0"
# What a site list may not say. Each is one bad line in an otherwise good list, and the whole file is refused.
n=0; bad=('everywhere|hide p' 'everywhere|allow example.com' 'a.com|run alert(1)' 'a.com|hide p { color: red }' 'a.com|hide +js(set, a.b, 1)' 'a.com|style p { background: url(//x.org) }' 'a.com|style p { color: red\3b }'
  'co.uk|hide p' 'com|hide p' '*|hide p' 'a.com|block script /a/' 'a.com|block script b.com/x$redirect=y' 'a.com|block script ~(' 'a.com|set location.href to 0' 'a.com|set a.b to http://x.org' "a.com|hide p:style(color: red)" 'a.com|hide' 'a.com|forget everything' 'a.com|stop scripts')
for b in $bad; do print -r -- "name: Bad
${b%%\|*}
  ${b#*\|}" > "$TMP/bad.txt"; [[ "$(T lists add "$TMP/bad.txt")" == *"was not added; "[12]" line"* ]] && n=$((n + 1)) || echo "      let in: $b"; done
check "what a list may not say is refused" "$n" "${#bad}"
check "and nothing of it is kept" "$(ls "$TOQUE_HOME/site-lists")" "papers.txt"
# The ones that go with this copy, if any
for f in BoltOns/site-lists/*.txt(N); do check "${f:t} is all in order" "$(T lists add "$f" --check | grep -c 'is a list Toque can use')" "1"; done
# A site added by hand
T paywalls add news.example >/dev/null
check "paywalls add: its cookies and storage go" "$(T lists for https://www.news.example/a | grep -cE 'remove-cookie|storage-item')" "3"
check "paywalls add: once" "$(T paywalls add news.example)" "Already added."
T paywalls add news.example --hide '#gate' >/dev/null
check "paywalls add --hide" "$(T lists for https://news.example/ | grep -c '#gate')" "1"
check "paywalls add: a site only" "$(T paywalls add 'x y' | grep -c 'is not a site')" "1"
(( fails == 0 )) || exit 1
echo "lists-check: all ok"
