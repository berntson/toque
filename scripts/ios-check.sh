#!/bin/zsh
# The iPhone app in the simulator, in a scratch home of its own: the same blocking cases as
# blocking-check.sh (made-up lists), then dark pages, a site's choices, private tabs, downloads, a file
# from the Mac, and tabs kept. Needs scripts/ios.sh build, scripts/build.sh and a simulator that is on.
#   scripts/ios-check.sh [SIMULATOR]
#   scripts/ios-check.sh [SIMULATOR] --safari   the blocking cases in Safari, by the extensions, which must
#                                               be on there first (Settings, Apps, Safari, Extensions);
#                                               docs/IPHONE.md says which cases cannot pass
set -uo pipefail
cd "${0:A:h}/.."
D="${1:-booted}" ROOT="$PWD"
APP="${TOQUE_IOS_BUILD:-$HOME/Library/Caches/ToqueBuild/ios}/Build/Products/Debug-iphonesimulator/Toque.app"
ID="$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist" 2>/dev/null)"
NEW=$(find Sources/BrowserCore Resources ios/Toque -type f -newer "$APP/Toque" 2>/dev/null | head -1)
[[ -x "$APP/Toque" && -z "$NEW" ]] || { echo "ios-check: the built app is older than the code (${NEW:-no app}); run scripts/ios.sh build"; exit 1; }
TMP="$(mktemp -d /tmp/toque-ios.XXXXXX)"; H="$TMP/home"
mkdir -p "$TMP/www" "$H/cache/lists"
for id in $(sed -n 's/^ *List(id: "\([^"]*\)".*/\1/p' Sources/BrowserCore/Blocking/Blocklists.swift); do echo '! made up' > "$H/cache/lists/$id.txt"; done
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -I test/blocking/make.py "$TMP" "$P"
echo 'made up' > "$TMP/www/file.bin"; echo '<title>Second</title><body style="background:white">second' > "$TMP/www/two.html"; cp test/bugs/dark.html test/bugs/cover.html "$TMP/www/"
python3 -I test/blocking/serve.py "$P" "$TMP/www" >/dev/null 2>&1 & S=$!
trap 'xcrun simctl terminate "$D" $ID 2>/dev/null; kill $S 2>/dev/null; rm -rf "$TMP"' EXIT
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "  ok    $1"; else echo "  FAIL  $1: wanted '$3', got '${2:0:200}'"; (( fails++ )); fi }
# Runs steps (stdin), prints what each gave.
go() {
  cat > "$TMP/steps"; rm -f "$TMP/steps.out"
  SIMCTL_CHILD_TOQUE_HOME="$H" SIMCTL_CHILD_TOQUE_TRIAL="$TMP/steps" xcrun simctl launch --terminate-running-process "$D" $ID >/dev/null || return 1
  for i in {1..300}; do [[ -f "$TMP/steps.out" ]] && break; sleep 0.2; done
  cat "$TMP/steps.out" 2>/dev/null || echo "the app never finished its steps"
}
xcrun simctl install "$D" "$APP" || exit 1
U="http://localhost:$P"
if [[ "${2:-}" == --safari ]]; then
  C="$(xcrun simctl get_app_container "$D" $ID groups | awk -F'\t' '{ print $2; exit }')/Library/Caches/Toque"
  rm -rf "$C/lists.kept"; [[ -d "$C/lists" ]] && mv "$C/lists" "$C/lists.kept"; cp -R "$H/cache/lists" "$C/lists"
  export SIMCTL_CHILD_TOQUE_CACHE="$C"
  print 'safari' | go
  xcrun simctl openurl "$D" "$U/"; sleep 4   # wakes the extension, which Safari starts on the first page
  xcrun simctl openurl "$D" "$U/?send"
  for i in {1..100}; do [[ -f "$TMP/www/results.json" ]] && break; sleep 0.2; done
  python3 -I test/blocking/judge.py "$TMP/expect.json" < "$TMP/www/results.json" | sed 's/blocking-check/blocking in Safari/'
  ls "$C/lists/safari" | wc -l | sed 's/^ */blockers used: /'
  rm -rf "$C/lists"; [[ -d "$C/lists.kept" ]] && mv "$C/lists.kept" "$C/lists"
  exit
fi
TOQUE_HOME="$TMP/mac" bin/toque bookmarks add https://example.com/ --title "From the Mac" >/dev/null
TOQUE_HOME="$TMP/mac" bin/toque keywords add zz "$U/two.html?q=%s" >/dev/null
TOQUE_HOME="$TMP/mac" bin/toque carry export "$TMP/mac.toquecarry" >/dev/null

go <<X | tail -1 | python3 -I test/blocking/judge.py "$TMP/expect.json" | sed 's/blocking-check/blocking on iPhone/' || (( fails++ ))
run settings set dark.mode off
open $U/
until window.results ? JSON.stringify(results) : ""
X
# out[N]: what step N gave
out=("${(@f)$(go <<X
bring $TMP/mac.toquecarry
run bookmarks
bring $TMP/mac.toquecarry
open $U/two.html
eval getComputedStyle(document.body).backgroundColor
run site localhost dark on
sleep 1
eval getComputedStyle(document.body).backgroundColor
run history
private $U/two.html?secret
run history
run site localhost version desktop
open $U/two.html?wide
eval navigator.userAgent
open $U/two.html?dl
eval (() => { const a = document.createElement('a'); a.href = '/file.bin'; a.download = 'made up.bin'; document.body.append(a); a.click(); return 1 })()
download
run click e1
run site off.example.com block off
compile
sleep 2
X
)}")
check "a file from the Mac comes in" "$out[1]" "1 bookmark, 1 setting"
check "and its bookmark is there" "$out[2]" "From the Mac"
check "and a second time brings nothing" "$out[3]" "nothing new"
check "a page opens" "$out[4]" "two.html"
check "light, as it was made" "$out[5]" "255, 255, 255"
check "dark when the site is" "$([[ "$out[8]" == rgb* && "$out[8]" != *"255, 255, 255"* ]] && echo dark || echo "$out[8]")" "dark"
check "history has the page" "$out[9]" "two.html"
check "and not the private one" "$([[ "$out[11]" == *secret* ]] && echo there || echo absent)" "absent"
check "the desktop version is asked for" "$out[14]" "Macintosh"
check "a download arrives" "$out[17]" "done"
check "commands that need the Mac's window say so" "$out[18]" "isn't on iPhone"
n=$([[ -d BoltOns/site-lists ]] && echo 6 || echo 5)   # one more with a site list, which a shared copy lacks
check "the files for Safari are sound, with the site let off" "$out[20]" "$n sound, $n let off.example.com"
out=("${(@f)$(go <<X
tab 1
sleep 1
open $U/
sleep 1
place
show tabs
sleep 0.3
place
sleep 1
place
hide
sleep 1
place
run settings set dark.mode on
run site localhost dark unset
open $U/dark.html?night
sleep 2
eval getComputedStyle(logo).fill
open $U/dark.html?plain
sleep 2
eval getComputedStyle(note).backgroundColor
open $U/dark.html?picture
sleep 3
eval getComputedStyle(over).color
eval getComputedStyle(push).color === "rgb(17, 17, 17)" ? "as made" : "darkened"
eval getComputedStyle(below).color === "rgb(29, 29, 31)" ? "as made" : "darkened"
open $U/dark.html?logos
sleep 3
eval [inked, onpicture, mixed, solid, blue].map((i) => i.hasAttribute("data-toque-logo") ? "turned" : "kept").join()
X
)}")
# A page that asks for the whole screen, as Google's results do, stays below the clock (hopper#2571).
cover=("${(@f)$(go <<X
open $U/cover.html
sleep 0.5
top
eval getComputedStyle(bar).paddingTop
eval scrollTo(0, 300)
sleep 0.3
eval scrollTo(0, 0)
sleep 0.5
top
focus #q
sleep 1.5
top
X
)}")
clear() { [[ "$1" =~ '^off 0, inset ([0-9]+) of ([0-9]+)' && $match[1] == $match[2] && $match[1] -gt 0 ]] && echo clear || echo "$1"; }
check "a page that asks for the whole screen starts below the clock" "$(clear "$cover[3]")" "clear"
check "and leaves no second gap there" "$cover[4]" "0px"
check "and scrolls back to there" "$(clear "$cover[9]")" "clear"
check "and stays there with the keyboard up" "$(clear "$cover[12]")" "clear"
check "a page dark by itself keeps its colours" "$out[18]" "rgb(255, 255, 255)"
check "a light one is darkened, its variables too" "$out[21]" "rgb(27, 30, 31)"
check "words on a light picture keep their colour" "$out[24]" "rgb(29, 29, 31)"
check "but not on a button there" "$out[25]" "darkened"
check "nor beside the picture" "$out[26]" "darkened"
check "a dark logo is turned light, other pictures kept" "$out[29]" "turned,kept,kept,kept,turned"
check "tabs are back after the app is ended" "$out[1]" "two.html"
check "a page has its picture taken" "$out[5]" "shown, picture"
check "but not on its way to the tab view" "$out[8]" "no picture"
check "where it is hidden" "$out[10]" "hidden, no picture"
check "and it is back in its place after" "$out[13]" "shown, picture"
(( fails == 0 )) && echo "ios-check: all passed" || { echo "ios-check: $fails failed"; exit 1; }
