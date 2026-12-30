#!/bin/zsh
# The core has nothing personal in it (docs/BOLT-ONS.md): looks through every tracked or new file
# outside BoltOns/ for this Mac's account and full name, home folders, email addresses, and the words
# in BoltOns/personal-words.txt. The bundle identifier (net.NAME…) is allowed: macOS keeps cookies under it.
# Allowed too are the copyright line and the README's line on who designed it.
#   core-check.sh            the search (instant)
#   core-check.sh --build    also builds the core without BoltOns/ (about a minute) and tries it
set -uo pipefail
cd "${0:A:h}/.."
words=("\\b$(id -un)\\b" '(?-i:/Users/[a-z])')
for w in $(id -F); do (( ${#w} > 2 )) && words+=("\\b$w\\b"); done
[[ -f BoltOns/personal-words.txt ]] && while IFS= read -r w; do [[ -n $w && $w != \#* ]] && words+=("$w"); done < BoltOns/personal-words.txt
files=("${(@f)$(git ls-files --cached --others --exclude-standard -- . ':!BoltOns' ':!Resources/vendor' ':!*.png')}")
hits=$(perl -CSD -e '
  my $re = join "|", map { "(?:$_)" } split /\x1f/, shift @ARGV;
  for my $f (@ARGV) { open my $h, "<", $f or next; while (<$h>) {
    next if $f eq "LICENSE" && /^Copyright \(c\)/ or $f eq "README.md" && /^Toque was designed by [\w ]+ and written with Claude\.$/;
    my $l = $_; s/net\.[a-z]+(?=[.\/])//g;
    s/[\w.+-]+\@(?:[\w-]+\.)*(?:example\.(?:com|org|edu)|x\.io|b\.c)\b//g;
    print "$f:$.: $l" if /$re/i or /[\w.+-]+\@[\w-]+\.(?:com|org|net|edu|ca|io)\b/;
  } }' "${(pj:\x1f:)words}" "${files[@]}") || { echo "FAIL  the search itself broke"; exit 1; }
if [[ -n $hits ]]; then print -r -- "$hits" | cut -c1-200; echo "FAIL  the core names something personal"; exit 1; fi
echo "ok    nothing personal in the core (${#files} files)"
[[ ${1:-} == --build ]] || exit 0

TMP="$(mktemp -d /tmp/toque-core.XXXXXX)"
trap 'TOQUE_HOME="$TMP/home" "$C/src/bin/toque" quit >/dev/null 2>&1; rm -rf "$TMP"' EXIT
C="$HOME/Library/Caches/ToqueBuild-coreonly"   # one place, so a second run rebuilds only what changed
rm -rf "$C/new"; mkdir -p "$C/new" "$C/src"
for f in $files; do [[ -f $f ]] && print -r -- "$f"; done | cat - <(git ls-files Resources/vendor '*.png') | tar cf - -T - | tar xf - -C "$C/new"
rsync -a --checksum --delete --exclude /build-mac.noindex --exclude /bin "$C/new/" "$C/src/"; rm -rf "$C/new"
( cd "$C/src" && TOQUE_BUILD_DIR="$C/build" scripts/build.sh ) || { echo "FAIL  the core does not build without BoltOns/"; exit 1; }
unset TOQUE_SETTINGS_DIR TOQUE_APP
T() { TOQUE_HOME="$TMP/home" "$C/src/bin/toque" "$@" 2>&1; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }
check "no saved logins" "$(T logins)" "No saved logins."
check "no sign-in routes" "$(T signin routes)" "No sign-in routes."
check "no addresses kept alive" "$(T settings get session.keepAlive)" "[]"
print -r '{"name":"Ex","signInHost":"login.example.edu","signedInCookie":{"host":"example.edu","name":"s"},"steps":[{"at":"https://example.edu/","click":"Sign in"}]}' > "$TMP/ex.json"
print -r '{"name":"Bad","signInHost":"a.example","signedInCookie":{"host":"a.example","name":"s"},"steps":[{"at":"https://a.example*","click":"x"}]}' > "$TMP/bad.json"
check "route add" "$(T signin route add "$TMP/ex.json")" "Added the sign-in route Ex"
check "route listed" "$(T signin routes)" "https://example.edu/"
check "route with an open host refused" "$(T signin route add "$TMP/bad.json")" "https address with its path"
check "route remove" "$(T signin route remove Ex; T signin routes)" "No sign-in routes."
T bookmarks add https://example.com/ --title Ex --for user --as user >/dev/null
check "a new database's owner is user" "$(sqlite3 "$TMP/home/browser.sqlite" "SELECT DISTINCT added_by FROM bookmarks")" "user"
check "the app starts" "$(T open about:blank --for user --note mine >/dev/null; T tabs)" "[user · mine"
(( fails == 0 )) || exit 1
echo "core-check: all ok"
