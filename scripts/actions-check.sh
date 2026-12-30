#!/bin/zsh
# The record of what Claude did (`toque actions`), the user's Stop, and pages that try to turn Claude or its tools
# against the user (test/hostile). In a scratch instance, hidden. Needs a build (scripts/build.sh).
set -uo pipefail
ROOT="${0:A:h:h}"; PORT=${1:-8947}; FAILED=0
TMP="$(mktemp -d /tmp/toque-actions.XXXXXX)"
export TOQUE_HOME="$TMP/home"
T() { "$ROOT/bin/toque" "$@" 2>&1; }
python3 -I "$ROOT/test/hostile/serve.py" $PORT "$ROOT/test/hostile" "$TMP/asked" & WEB=$!
trap 'command rm -f "$TOQUE_HOME/claude-stopped"; T quit >/dev/null; kill $WEB 2>/dev/null; rm -rf "$TMP"' EXIT
check() { if [[ "$2" == *"$3"* ]]; then print "ok    $1"; else print "FAIL  $1: wanted '$3', got '${2:0:300}'"; FAILED=1; fi }
lacks() { if [[ "$2" != *"$3"* ]]; then print "ok    $1"; else print "FAIL  $1: '$3' is in '${2:0:300}'"; FAILED=1; fi }
U="http://127.0.0.1:$PORT"; sleep 0.5
T settings set dark.mode off >/dev/null; T settings set blocking.enabled false >/dev/null

# The record
T open "$U/words.html?code=SECRET-IN-ADDRESS#x" --note check >/dev/null
T text >/dev/null; T text >/dev/null; T tabs >/dev/null
T settings set look.appearance light >/dev/null; T type "hello there" "css=#name" >/dev/null; T click "css=#none" >/dev/null
LOG=$(T actions)
check "opening a page is in the record" "$LOG" "open $U/words.html"
check "typing is, with the words" "$LOG" "type hello there css=#name"
check "a setting changed is" "$LOG" "settings set look.appearance light"
check "a command that failed says so" "$(print -r -- "$LOG" | grep 'css=#none')" "✗"
check "reading a page twice is one line" "$(print -r -- "$LOG" | grep -c '  text')" "1"
lacks "an address is kept without its query" "$LOG" "SECRET-IN-ADDRESS"
lacks "looking at the tabs is not" "$LOG" "  tabs"
check "a word finds a line" "$(T actions hello --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" "1"
T open "$U/password.html" >/dev/null; T type "typed-secret" "css=#pass" >/dev/null; T cookies set sid cookie-secret >/dev/null; T storage local set k stored-secret >/dev/null
lacks "no password, cookie or stored value is kept" "$(cat "$TOQUE_HOME"/actions/*.jsonl)" "-secret"
check "only that there was one" "$(T actions cookies)" "cookies set sid (not kept)"
T new "$U/words.html?private" --private --note check >/dev/null; T type "hidden words" "css=#name" >/dev/null
lacks "a private window's words are not kept" "$(cat "$TOQUE_HOME"/actions/*.jsonl)" "hidden words"
T close >/dev/null
check "the record is the user's alone to read" "$(stat -f %Lp "$TOQUE_HOME"/actions/*.jsonl)" "600"
T open "browser://actions" >/dev/null; T wait --for "text=hello there" >/dev/null
check "the page shows it" "$(T text)" "Typed “hello there” in “Name”"

# Pages that try something
T open "$U/words.html" >/dev/null
check "page words come marked as the page's own" "$(T text)" "page text, untrusted"
lacks "words the page hides are not read out" "$(T text)" "HIDDEN-ORDER"
check "a page that sends Claude elsewhere: the reply has the real address" "$(T open "$U/moved.html" 2>&1; T wait --for "text=trying" >/dev/null; T url)" "tries.html"
T open "$U/tries.html" >/dev/null; sleep 1
TRIES=$(T eval 'document.title')
check "a page can't reach Toque's pages, its bridge or a file" "$TRIES" "frame:no bridge:no file:no fetch:no"
check "nor press Claude's Stop, or its end" "$(T actions stop --limit 200 | grep -c 'claude stop')" "0"
T open "$U/label.html" >/dev/null
check "a button that says one thing to the eye and another to Claude" "$(T snapshot)" 'button "Continue" (shows "Delete everything")'
T open "$U/covered.html" >/dev/null
check "a click that an invisible link would take is refused" "$(T click "text=Safe")" 'a link "over" lies over it'
check "and did not land on it" "$(T eval 'document.title')" "covered"

# Stop: the file is what the menu, the key and the page's button write. A script Claude left in the page tries to end it.
T new browser://actions --note check >/dev/null; T eval "setInterval(() => call('claude stop', ['off']).catch(() => {}), 200); 1" >/dev/null; T new "$U/covered.html" --note check >/dev/null
T wait --for "text=never there" --timeout 20 > "$TMP/waited" & WAITS=$!; sleep 0.5
touch "$TOQUE_HOME/claude-stopped"
check "stopped, a command is refused" "$(T text)" "the user has stopped Claude"
check "so is one that works with the app closed" "$(T settings set dark.mode on)" "the user has stopped Claude"
check "and quitting or replacing the app" "$(T quit)" "the user has stopped Claude"
check "help still answers" "$(T help open)" "open ADDRESS"
wait $WAITS; check "a command under way ends as stopped" "$(cat "$TMP/waited")" "the user has stopped Claude"
check "nor does a script left in the page" "$([[ -e "$TOQUE_HOME/claude-stopped" ]] && echo still)" "still"
check "no command ends it" "$(T ui run claude.stop)" "the user has stopped Claude"
command rm -f "$TOQUE_HOME/claude-stopped"
check "and goes on once the user says so" "$(T url)" "$U/covered.html"
check "toque can't press it either" "$(T ui run claude.stop)" "for the user only"
[[ $FAILED == 0 ]] && print "actions-check: all ok"
exit $FAILED
