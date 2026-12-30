#!/bin/zsh
# Checks that the user's windows and Claude's hidden ones share one cookie jar, and that private
# windows and profiles keep their own: session and persistent cookies set in a visible window reach
# a hidden one and back, and session cookies (a profile's too) outlast quits. Runs a scratch instance of the build (TOQUE_HOME); its window shows for a
# moment. Needs a build (scripts/build.sh). Cleans up after itself, the scratch cookie jar included.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-jar.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP
T() { "$ROOT/bin/toque" "$@"; }
swiftc -O test/unseal.swift -o "$TMP/unseal" || exit 1
SEALED="$TOQUE_HOME/session-cookies.sealed" PLAIN="$TOQUE_HOME/session-cookies.json"
unseal() { "$TMP/unseal" "$TOQUE_HOME/cookies.key" "$SEALED"; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }
got() { T eval "document.getElementById('got').textContent" --tab "$1"; }
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 test/cookies.py "$P" >/dev/null 2>&1 & S=$!
cleanup() {
  T quit >/dev/null 2>&1
  kill $S 2>/dev/null
  local h store
  for h in "$TOQUE_HOME" "$TMP/other"; do
    store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$h")
    rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store"
  done
  rm -rf "$TMP"
}
trap cleanup EXIT
sleep 0.5
U="http://localhost:$P"
# `new` makes its tab the target; `where` says which it is.
id() { cat >/dev/null; T where --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["tab"])'; }
info() { T tabs --json | python3 -c 'import json, sys; print(next(t[sys.argv[2]] for t in json.load(sys.stdin) if t["id"] == int(sys.argv[1])))' "$1" "$2"; }

# A visible window (the user's) and a hidden one (Claude's).
vis=$(T new "$U/set/visible" --window --for user | id)
T show >/dev/null
hid=$(T new "$U/" --window | id)
check "visible window shows" "$(info "$vis" visible)" "True"
check "hidden window stays hidden" "$(info "$hid" visible)" "False"
T open "$U/read" --tab "$hid" >/dev/null
check "visible → hidden" "$(got "$hid")" "visible_persistent visible_session"
T open "$U/set/hidden" --tab "$hid" >/dev/null
T open "$U/read" --tab "$vis" >/dev/null
check "hidden → visible" "$(got "$vis")" "hidden_persistent hidden_session"
# Claude's tab opened beside the user's front tab lands in the same window, with the same jar.
beside=$(T new "$U/read" --tab "$vis" | id)
check "new --tab: in that window" "$(info "$beside" window)" "$(info "$vis" window)"
check "new --tab: same jar" "$(got "$beside")" "hidden_session"
# A sign-in service allowed in a site's frames: its secure cookies are copied there, follow changes, and go.
part() { T cookies --host login.example.org --json --values --tab "$hid" | python3 -c 'import json, sys; print(sorted((c["name"], c["value"], c.get("partition", "own")) for c in json.load(sys.stdin)))'; }
settle() { for i in {1..24}; do [[ "$(part)" == *"$1"* ]] && break; sleep 0.25; done; part; }
T settings set privacy.framedSignIns '["login.example.org under app.example"]' >/dev/null
T cookies set FrameA one --host login.example.org --secure --tab "$hid" >/dev/null
T cookies set FrameB plain --host login.example.org --tab "$hid" >/dev/null
check "framed sign-in: copied for that site" "$(settle "'one', 'https://app.example'")" "('FrameA', 'one', 'https://app.example')"
T cookies set FrameA two --host login.example.org --secure --tab "$hid" >/dev/null
check "framed sign-in: follows a change" "$(settle "'two', 'https://app.example'")" "[('FrameA', 'two', 'https://app.example'), ('FrameA', 'two', 'own'), ('FrameB', 'plain', 'own')]"
# Another copy of Toque, with nothing on its list, must not make this one forget what it copied.
TOQUE_HOME="$TMP/other" "$ROOT/bin/toque" open "$U/" >/dev/null; sleep 1; TOQUE_HOME="$TMP/other" "$ROOT/bin/toque" quit >/dev/null
T settings set privacy.framedSignIns '[]' >/dev/null
for i in {1..24}; do [[ "$(part)" != *app.example* ]] && break; sleep 0.25; done
check "framed sign-in: off the list, copies go" "$(part)" "[('FrameA', 'two', 'own'), ('FrameB', 'plain', 'own')]"
# A relaunch keeps session cookies (many single sign-ons are only those), and so does a plain quit.
# State for one sign-in in progress is not kept (hopper#1520).
T cookies set _opensaml_req_ss%3Amem%3Ajarcheck x --host localhost --tab "$hid" >/dev/null
check "sign-in state set" "$(T cookies --host localhost --tab "$hid" | grep -c _opensaml_req_)" "1"
# A numbered family of session cookies that has outgrown the header budget is deleted (ADFS's
# SamlSession, 22 November 2026); a small session cookie and a persistent one of the same size stay.
big=$(python3 -c 'print("x" * 3000)')
T cookies set JarSmall x --host localhost --tab "$hid" >/dev/null
for n in "" 1 2 3; do T cookies set "JarGrow$n" "$big" --host localhost --tab "$hid" >/dev/null; done
for n in "" 1 2 3; do T cookies set "JarKept$n" "$big" --host localhost --days 2 --tab "$hid" >/dev/null; done
for i in {1..40}; do [[ "$(T cookies --host localhost --tab "$hid" | grep -c JarGrow)" == 0 ]] && break; sleep 0.25; done
check "over budget: the growing session family goes" "$(T cookies --host localhost --tab "$hid" | grep -c JarGrow)" "0"
check "over budget: persistent cookies stay" "$(T cookies --host localhost --tab "$hid" | grep -c JarKept)" "4"
check "over budget: a small session cookie stays" "$(T cookies --host localhost --tab "$hid" | grep -c JarSmall)" "1"
for n in "" 1 2 3; do T cookies set "JarKept$n" x --host localhost --days 2 --tab "$hid" >/dev/null; done
T relaunch >/dev/null
for i in {1..50}; do T tabs >/dev/null 2>&1 && break; sleep 0.2; done
hid=$(T new "$U/read" --window | id)
check "relaunch keeps session cookies" "$(got "$hid")" "hidden_session visible_persistent visible_session"
check "relaunch drops sign-in state" "$(T cookies --host localhost --tab "$hid" | grep -c _opensaml_req_)" "0"
T quit >/dev/null; sleep 1
check "cookie file only the user can read" "$(stat -f %Lp "$SEALED" 2>&1)" "600"
check "cookie file sealed: no name shows in it" "$(grep -ac hidden_session "$SEALED")" "0"
check "cookie file opens with its key" "$(unseal | grep -c hidden_session)" "1"
check "and no plain one is left" "$([[ -e "$PLAIN" ]] && echo left || echo gone)" "gone"
# The first run of this build after one that kept a plain file: its sign-ins come over, and it goes.
unseal > "$PLAIN"; rm "$SEALED" "$TOQUE_HOME/cookies.key"
hid=$(T new "$U/read" --window | id)
check "quit keeps session cookies" "$(got "$hid")" "hidden_session visible_persistent visible_session"
check "a plain cookie file is sealed and goes" "$(sleep 1.5; [[ -e "$SEALED" && ! -e "$PLAIN" ]] && unseal | grep -c hidden_session)" "1"
# Off: a quit forgets them and leaves no file.
T settings set session.keepSignIns false >/dev/null
T quit >/dev/null; sleep 1
check "off: no cookie file" "$([[ -e "$SEALED" || -e "$PLAIN" ]] && echo left || echo gone)" "gone"
hid=$(T new "$U/read" --window | id)
check "off: quit forgets session cookies" "$(got "$hid")" "visible_persistent"
T open "$U/read" --tab "$hid" >/dev/null
check "off: session cookies gone" "$([[ "$(got "$hid")" == *_session* ]] && echo kept || echo gone)" "gone"
T settings set session.keepSignIns true >/dev/null
# A copy keeps nothing alive until told to, so give it an address (nothing listens there).
T keepalive add "http://localhost:9/account" >/dev/null
check "keepalive answers" "$(T keepalive)" "About every 15 minutes"
# Private windows and profiles keep their own jars.
priv=$(T new "$U/read" --private | id)
check "private: own jar" "$(got "$priv")" "server got: none"
prof=$(T new "$U/read" --profile jarcheck | id)
check "profile: own jar" "$(got "$prof")" "server got: none"
# A profile's session cookies outlast runs with none of its tabs open (docket#2052): the keep-alive
# job's run, and a launch quit before a profile tab opens.
T open "$U/set/prof" --tab "$prof" >/dev/null
sleep 2
T quit >/dev/null; sleep 1
saved() { unseal | python3 -c 'import json, sys; print(" ".join(c["name"] for j in json.load(sys.stdin) if j["profile"] == "jarcheck" for c in j["cookies"]) or "none")' 2>&1; }
check "profile: quit keeps its session cookie" "$(saved)" "prof_session"
APP="${TOQUE_APP:-$ROOT/build-mac.noindex/Toque.app}"
open -W -g -j -n -a "$APP" --env "TOQUE_HOME=$TOQUE_HOME" --args --keepalive-once & O=$!
# The job waits 2-40 s on its own (KeepAlive.once) before it pings and quits.
for i in {1..300}; do kill -0 $O 2>/dev/null || break; sleep 0.2; done
kill -0 $O 2>/dev/null && { echo "FAIL  --keepalive-once did not quit"; fails=$((fails + 1)); kill $O 2>/dev/null; T quit >/dev/null 2>&1; }
check "profile: --keepalive-once keeps it" "$(saved)" "prof_session"
T tabs >/dev/null; T quit >/dev/null; sleep 1
check "profile: launch and quit keep it" "$(saved)" "prof_session"
prof=$(T new "$U/read" --profile jarcheck | id)
check "profile: session cookie back after relaunch" "$(got "$prof")" "prof_session"
T close --tab "$prof" >/dev/null 2>&1
T profiles remove jarcheck --apply >/dev/null 2>&1

# With the key in the login keychain, as in ordinary use; and a sealed file whose key is gone does no harm.
T quit >/dev/null 2>&1; sleep 1
rm -f "$SEALED" "$PLAIN" "$TOQUE_HOME/cookies.key"
export TOQUE_TEST_KEYCHAIN=1
item=(-s "Toque Cookies" -a "scratch:$TOQUE_HOME")
hid=$(T new "$U/set/chain" --window | id); sleep 2; T quit >/dev/null; sleep 1
check "keychain: sealed, no plain file, no key file" "$([[ -e "$SEALED" && ! -e "$PLAIN" && ! -e "$TOQUE_HOME/cookies.key" ]] && echo yes)" "yes"
check "keychain: the item is there" "$(security find-generic-password "${item[@]}" 2>&1 | grep -c '"svce"')" "1"
hid=$(T new "$U/read" --window | id)
check "keychain: session cookies back" "$(got "$hid")" "chain_session"
T quit >/dev/null; sleep 1
security delete-generic-password "${item[@]}" >/dev/null 2>&1
hid=$(T new "$U/read" --window | id)
check "keychain: without its key the browser still starts" "$(got "$hid")" "chain_persistent"
T quit >/dev/null; sleep 1
security delete-generic-password "${item[@]}" >/dev/null 2>&1

(( fails == 0 )) && echo "all ok" || { echo "$fails failed"; exit 1; }
