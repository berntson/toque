#!/bin/zsh
# Checks that a page in a ghost window keeps working however the Mac is (locked, display asleep,
# unlocked), and that a hidden window stays hidden (SPEC, "Claude's windows"). Drives test/visible.html in a scratch instance of the build (its own data
# folder and cookie jar, never the user's running app), leaves it idle long enough for App Nap to start
# (IDLE seconds, default 90), then reads what the page saw. Run it locked to check the focus too:
# `scripts/visible-check.sh` from a session that keeps running while the screen is locked.
# Needs a build (scripts/build.sh). Cleans up after itself.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
IDLE="${IDLE:-90}"; (( IDLE < 30 )) && IDLE=30   # the summary covers the last 20 seconds
TMP="$(mktemp -d /tmp/toque-visible.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP
T() { "$ROOT/bin/toque" "$@"; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }
num() { python3 -c 'import json, sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"; }
atleast() { if (( $(num "$2" "$3") >= $4 )); then echo "ok    $1 ($3 $(num "$2" "$3"))"; else echo "FAIL  $1: $3 $(num "$2" "$3") < $4"; fails=$((fails + 1)); fi; }
locked() { ioreg -n Root -d1 -a | grep -A1 IOConsoleLocked | grep -q true && echo yes || echo no; }

cp test/visible.html "$TMP/"
PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server "$PORT" --bind 127.0.0.1 -d "$TMP" >/dev/null 2>&1 & SERVER=$!
cleanup() {
  T quit >/dev/null 2>&1
  kill $SERVER 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
sleep 0.5
URL="http://localhost:$PORT/visible.html"

echo "screen locked at start: $(locked); display: $(pmset -g log | grep -E 'Display is turned' | tail -1 | grep -oE 'turned (on|off)')"
T open "$URL" >/dev/null || { echo "FAIL  open"; exit 1; }
HIDDEN=$(T tabs --json | python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["id"])')
T new "$URL" --note "visible-check ghost" >/dev/null
GHOST=$(T tabs --json | python3 -c 'import json, sys; print(max(t["id"] for t in json.load(sys.stdin)))')
T ghost on --tab "$GHOST" >/dev/null
T eval 1 --tab "$GHOST" >/dev/null   # an action: this ghost is the one Claude acted in last
echo "idle for $IDLE seconds…"
sleep "$IDLE"
state=$(locked)
G=$(T eval 'JSON.stringify(__summary(20))' --tab "$GHOST")
H=$(T eval 'JSON.stringify(__summary(20))' --tab "$HIDDEN")
echo "ghost:  $G"
echo "hidden: $H"
echo "screen locked at the end: $state"

check "ghost is visible" "$(num "$G" visible)" "True"
atleast "ghost animation frames run at the display's rate" "$G" rafPerSec 50
atleast "ghost 50 ms interval is not throttled" "$G" intervalPerSec 15
atleast "ghost setTimeout(0) chain is not throttled" "$G" chainPerSec 100
atleast "ghost renders (IntersectionObserver)" "$G" ioPerSec 5
if [[ "$state" == yes ]]; then
  check "ghost is focused behind the lock" "$(num "$G" hasFocus)" "True"
else
  check "ghost is not focused while unlocked" "$(num "$G" hasFocus)" "False"
fi
check "hidden window says hidden" "$(num "$H" hidden)" "True"
check "hidden window gets no frames" "$(num "$H" rafPerSec)" "0"
check "hidden window is not focused" "$(num "$H" hasFocus)" "False"

# Behind the lock only one ghost is focused at a time: the one Claude acted in last.
if [[ "$state" == yes ]]; then
  T new "$URL" --note "visible-check second ghost" >/dev/null
  SECOND=$(T tabs --json | python3 -c 'import json, sys; print(max(t["id"] for t in json.load(sys.stdin)))')
  T ghost on --tab "$SECOND" >/dev/null
  T eval 1 --tab "$SECOND" >/dev/null
  sleep 1
  sleep 1
  # Read from the titles: an eval is an action and would move the focus to the tab it reads.
  title() { T tabs --json | python3 -c 'import json, sys; print(next(t["title"] for t in json.load(sys.stdin) if t["id"] == int(sys.argv[1])))' "$1"; }
  check "second ghost acted in takes the focus" "$(title "$SECOND")" "focus=true"
  check "first ghost lost it (blur)" "$(title "$GHOST")" "focus=false last=blur"
fi

# With the setting off, the ghost is never focused.
T settings set drive.ghostWhileLocked false >/dev/null
sleep 2
check "setting off: not focused" "$(T eval 'String(document.hasFocus())' --tab "$GHOST")" "false"

(( fails == 0 )) && echo "all visible checks passed" || echo "$fails failed"
exit $(( fails > 0 ))
