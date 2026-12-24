#!/bin/zsh
# Switching a kind of blocking off and on (blocking.annoyances, blocking.paywalls) while the browser
# runs, with made-up lists, in a scratch instance of the build. Nothing is downloaded. Cleans up after itself.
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
echo 'localhost#$#.wall { display: none !important; }' >> "$TOQUE_HOME/cache/lists/bypass-paywalls.txt"
echo '<title>News</title><p class=ad>ad</p><p class=banner>banner</p><p class=wall>wall</p><p class=story>story</p>' > "$TMP/www/index.html"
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
T settings set dark.mode off >/dev/null
T new "http://localhost:$P/" >/dev/null
# What shows, once it is as wanted or after ten seconds (the lists change in the background).
shows() { local got; for i in {1..20}; do T reload >/dev/null; got=$(T eval '[...document.querySelectorAll("p")].filter(e => getComputedStyle(e).display != "none").map(e => e.className).join(" ")'); [[ $got == "$1" ]] && break; sleep 0.5; done; print -r -- "$got"; }
check "all blocked by default" "$(shows story)" "story"
T settings set blocking.paywalls false >/dev/null
check "paywalls off: only they show" "$(shows 'wall story')" "wall story"
T settings set blocking.annoyances false >/dev/null
check "cookie banners off too" "$(shows 'banner wall story')" "banner wall story"
T settings set blocking.paywalls true >/dev/null
check "paywalls on again" "$(shows 'banner story')" "banner story"
T settings unset blocking.annoyances >/dev/null
check "all on again" "$(shows story)" "story"
(( fails == 0 )) || exit 1
echo "lists-check: all ok"
