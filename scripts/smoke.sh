#!/bin/zsh
# Drives test/form.html in a hidden window of Claude's own and checks typing, a drop-down, a
# checkbox, an upload, a trusted submit, a dialog, a key, reading and a screenshot, all without the
# app coming forward. Needs the installed app. The page is copied outside ~/Documents (macOS asks
# for permission there). Cleans up after itself.
# TOQUE_HOME=/tmp/toque-smoke scripts/smoke.sh runs it against the build in a scratch instance.
set -uo pipefail
cd "${0:A:h}/.."
[[ -n "${TOQUE_HOME:-}" ]] && PATH="$PWD/bin:$PATH"   # the build, not the installed command
TMP="$(mktemp -d)"
# With TOQUE_HOME set it drives a scratch instance of the build instead (scripts/drive-check.sh does).
if [[ -n "${TOQUE_HOME:-}" ]]; then was_running=no; else was_running=$(pgrep -qf "Toque.app/Contents/MacOS" && echo yes || echo no); fi
fails=0
# A scratch instance quits however the script ends (Hopper #572).
[[ $was_running == no ]] && trap 'toque quit >/dev/null 2>&1' EXIT
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }
id_of() { print -r -- "$SNAP" | grep -F "$1" | head -1 | sed -E 's/^\[([0-9]+)\].*/\1/'; }

cp test/form.html "$TMP/form.html"
echo "hello upload" > "$TMP/upload.txt"
front_before=$(osascript -e 'tell application "System Events" to get name of first application process whose frontmost is true')

toque open --new "$TMP/form.html" >/dev/null || { echo "FAIL  open"; exit 1; }
TAB=$(toque where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])')
SNAP=$(toque snapshot)
toque type "Ada Lovelace" "$(id_of 'text "Name"')" >/dev/null
check "choose" "$(toque choose "$(id_of 'menu "Colour')" green)" "chose green"
toque click "$(id_of 'I agree')" >/dev/null
toque upload "$TMP/upload.txt" "$(id_of 'file "')" >/dev/null
toque click "$(id_of 'button "Send"')" >/dev/null
check "form" "$(toque eval "document.getElementById('out').textContent")" "sent name=Ada Lovelace colour=green agree=true file=upload.txt trusted=true"
toque click "$(id_of 'Ask a question')" >/dev/null
check "dialog" "$(toque dialog)" "confirm: Proceed?"
# A sheet would order the hidden window onto the screen (Hopper bug filed 1 November 2026).
check "dialog hidden" "$(toque ui state --json | TAB=$TAB python3 -c 'import json,os,sys; print(["on screen" if w["onScreen"] else "off screen" for w in json.load(sys.stdin)["windows"] if any(str(t["id"]) == os.environ["TAB"] for t in w["tabs"])])')" "['off screen']"
toque dialog accept >/dev/null
toque key escape >/dev/null
out=$(toque eval "document.getElementById('out').textContent")
check "confirm" "$out" "confirm=true trusted=true"
check "key" "$out" "escape trusted=true"
check "read" "$(toque read)" "Test form"
toque shot "$TMP/shot.png" >/dev/null
check "shot" "$(sips -g pixelWidth "$TMP/shot.png" 2>/dev/null | tail -1)" "pixelWidth"
check "hidden" "$(toque ui state --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print("active" if d["active"] else "inactive")')" "inactive"
front_after=$(osascript -e 'tell application "System Events" to get name of first application process whose frontmost is true')
check "focus" "$front_after" "$front_before"

toque close "$TAB" >/dev/null
[[ $was_running == no ]] && toque quit >/dev/null
rm -rf "$TMP"
(( fails == 0 )) && echo "smoke: all passed" || { echo "smoke: $fails failed"; exit 1; }
