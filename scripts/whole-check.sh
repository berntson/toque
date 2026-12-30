#!/bin/zsh
# Articles a page has loaded but hides (Resources/blocking/whole.js): the made-up pages in test/whole, each hiding its text in
# one of the ways sites do, and pages that must be left alone. In a scratch instance, hidden.
set -uo pipefail
ROOT="${0:A:h:h}"; PORT=${1:-8943}; FAILED=0
TMP="$(mktemp -d /tmp/toque-whole.XXXXXX)"
export TOQUE_HOME="$TMP/home"
T() { "$ROOT/bin/toque" "$@" 2>&1; }
python3 -m http.server $PORT --bind 127.0.0.1 --directory "$ROOT/test/whole" >/dev/null 2>&1 & WEB=$!
trap 'T quit >/dev/null; kill $WEB 2>/dev/null; rm -rf "$TMP"' EXIT
check() { if [[ "$2" == "$3" ]]; then print "ok    $1"; else print "FAIL  $1: $2 (wanted $3)"; FAILED=1; fi }
# Which numbered paragraphs can be read, whether the page scrolls, and whether the box over it shows.
LOOK='const ok = (p) => { if (!p.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false; const r = p.getBoundingClientRect(); for (let e = p; e; e = e.parentElement) { const s = getComputedStyle(e), q = e.getBoundingClientRect(); if (/blur/.test(s.filter) || (e !== document.body && e !== document.documentElement && s.overflowY === "hidden" && r.bottom > q.bottom + 1)) return false; } return true; };
const n = [...document.querySelectorAll("p")].filter(ok).map((p) => p.textContent.match(/Paragraph (\d+)/)?.[1]).filter(Boolean), box = document.querySelector("#offer,.tp-modal"), t = document.querySelector(".text");
return [n.join(""), /hidden/.test(getComputedStyle(document.documentElement).overflowY + getComputedStyle(document.body).overflowY) ? "locked" : "scrolls", box && getComputedStyle(box).display !== "none" ? "box" : "clear", t && getComputedStyle(t, "::after").backgroundImage !== "none" ? "faded" : ""].join(" ").trim();'
sees() { local got; for i in {1..12}; do got=$(T eval "$LOOK" | tail -1); [[ "$got" == "$3" ]] && break; sleep 0.25; done; check "$1" "$got" "$3"; }
T settings set dark.mode off >/dev/null; T lists convert >/dev/null
page() { T open "http://127.0.0.1:$PORT/$1.html" --note "whole-check" >/dev/null; [[ "${4:-}" ]] && sleep $4; sees "$2" "$1" "$3"; }
ALL=012345678
page hidden "hidden text shows, and no menu or share box with it" "$ALL scrolls clear"
page cut "text cut short is whole, and the fade over it is gone" "$ALL scrolls clear"
page blur "blurred text is sharp" "$ALL scrolls clear"
page cover "the box and the shade over it go, and the page scrolls" "$ALL scrolls clear"
page data "the text a page gives search engines is put after what it shows" "$ALL scrolls clear"
page later "a box that comes later goes too" "$ALL scrolls clear" 1.5
page free "a page that says nothing of paying is left alone" "$ALL locked box" 1.5
page nothing "where the text never came, the page stays as it is" "0 locked box" 1.5
page signin "a box with a password field stays" "$ALL scrolls box" 1.5
page cookies "a cookie notice stays" "$ALL scrolls box" 1.5
page copy "a copy for printing stays hidden" "$ALL scrolls clear" 1.5
T site 127.0.0.1 paywalls off >/dev/null
page hidden "off for one site" "01 scrolls clear" 1.5
T site 127.0.0.1 paywalls unset >/dev/null
T settings set blocking.paywalls false >/dev/null
page hidden "off with blocking.paywalls" "01 scrolls clear" 1.5
T site 127.0.0.1 paywalls on >/dev/null
page hidden "on for one site, with the setting off" "$ALL scrolls clear"
[[ $FAILED == 0 ]] && print "whole-check: all ok"
exit $FAILED
