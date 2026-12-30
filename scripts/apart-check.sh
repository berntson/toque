#!/bin/zsh
# Each site in a process of its own (privacy.separateSites): a frame that is stuck costs a moment, not the page; and several
# commands sent at once start one copy of the app (hopper#2600, #2601). In scratch instances, hidden. Needs a build.
set -uo pipefail
ROOT="${0:A:h:h}"; PORT=${1:-8951}; FAILED=0
TMP="$(mktemp -d /tmp/toque-apart.XXXXXX)"; export TOQUE_HOME="$TMP/home"
T() { "$ROOT/bin/toque" "$@" 2>&1; }
mkdir -p "$TMP/www"
print -r -- "<!doctype html><title>outer</title><h1>around a stuck one</h1><button onclick=\"document.title='pressed'\">Press</button><iframe src='http://127.0.0.1:$PORT/spin.html'></iframe>" > "$TMP/www/stuck.html"
print -r -- '<!doctype html><p>spinning<script>setTimeout(() => { for (;;); }, 1500)</script>' > "$TMP/www/spin.html"
python3 -I -m http.server $PORT --bind 127.0.0.1 --directory "$TMP/www" >/dev/null 2>&1 & WEB=$!
trap 'T quit >/dev/null; kill $WEB 2>/dev/null; rm -rf "$TMP"' EXIT
check() { if [[ "$2" == *"$3"* ]]; then print "ok    $1"; else print "FAIL  $1: wanted '$3', got '${2:0:300}'"; FAILED=1; fi }
quick() { local s=$SECONDS; "${@:3}" >/dev/null; (( SECONDS - s <= $2 )) && print "ok    $1" || { print "FAIL  $1: took $(( SECONDS - s )) s"; FAILED=1; } }

T settings set privacy.separateSites true >/dev/null; T settings set blocking.enabled false >/dev/null
P=(); for i in {1..6}; do T tabs >/dev/null & P+=($!); done; wait $P
check "six commands at once start one copy" "copies: $(lsof -t "$TOQUE_HOME/browser.sqlite" 2>/dev/null | sort -u | wc -l | tr -d ' ')." "copies: 1."
T open "http://localhost:$PORT/stuck.html" --note check >/dev/null
check "the frame has a process of its own" "$(T frames --json | python3 -c 'import json,sys; print(len({f.get("process") for f in json.load(sys.stdin)}))')" "2"
sleep 2; T frames >/dev/null
check "with the frame stuck, the page still reads" "$(T text)" "around a stuck one"
quick "and quickly" 4 T snapshot
T click "text=Press" >/dev/null; check "and answers a click" "$(T eval 'document.title')" "pressed"
check "the stuck frame says so" "$(T text --frame 1)" "answer"
[[ $FAILED == 0 ]] && print "apart-check: all ok"
exit $FAILED
