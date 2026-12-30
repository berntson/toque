#!/bin/zsh
# Signing in, end to end, with a password manager of made-up logins (test/BoltOns): builds a copy of
# the core with it (two minutes the first time) and drives that in a scratch instance on two local https sites.
# A password goes only into the page it was approved for, even when that page is on its way elsewhere.
set -uo pipefail
cd "${0:A:h}/.."
TMP="$(mktemp -d /tmp/toque-login.XXXXXX)"
export TOQUE_HOME="$TMP/home" TOQUE_SETTINGS_DIR="$TMP/settings"
unset TOQUE_APP
# One place for the copy, so a second run rebuilds only what changed.
C="$HOME/Library/Caches/ToqueBuild-login"
mkdir -p "$C/src" "$TMP/www" "$TOQUE_HOME" "$TOQUE_SETTINGS_DIR"
S=
cleanup() {
  "$C/src/bin/toque" quit >/dev/null 2>&1
  [[ -n $S ]] && kill $S 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  security delete-generic-password -s "Toque Logins" -a "scratch:$TOQUE_HOME" >/dev/null 2>&1
  security delete-generic-password -s "Toque Logins" -a "scratch:/private$TOQUE_HOME" >/dev/null 2>&1
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
git ls-files --cached --others --exclude-standard -- . ':!BoltOns' | while IFS= read -r f; do [[ -f $f ]] && print -r -- "$f"; done > "$TMP/files"
rm -rf "$C/new"; mkdir -p "$C/new"; tar cf - -T "$TMP/files" | tar xf - -C "$C/new"; mv "$C/new/test/BoltOns" "$C/new/BoltOns" || { echo "FAIL  test/BoltOns, the made-up logins, is missing"; exit 1; }
rsync -a --checksum --delete --exclude /build-mac.noindex --exclude /bin "$C/new/" "$C/src/"; rm -rf "$C/new"
( cd "$C/src" && TOQUE_BUILD_DIR="$C/build" scripts/build.sh >/dev/null ) || { echo "FAIL  the build"; exit 1; }
T() { "$C/src/bin/toque" "$@" 2>&1; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }

cp test/login.html test/login-kinds.html "$TMP/www/"
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
python3 -c '
import http.server, ssl, sys, time
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a): super().__init__(*a, directory=sys.argv[3])
    def do_GET(self):
        if self.path != "/slow": return super().do_GET()
        time.sleep(6); self.send_response(204); self.end_headers()   # no page: the old one stays
s = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[4])), H)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[1], sys.argv[2])
s.socket = c.wrap_socket(s.socket, server_side=True); s.serve_forever()
' "$TMP/cert.pem" "$TMP/key.pem" "$TMP/www" "$P" 2>/dev/null & S=$!
HASH=$(openssl x509 -in "$TMP/cert.pem" -outform der | shasum -a 256 | cut -d' ' -f1)
settings() { python3 -c 'import json,sys; json.dump({"security.chosenCertificates":[f"{h}:{sys.argv[2]} {sys.argv[3]}" for h in ("localhost","127.0.0.1","twin.localhost","refused.localhost","shop.localhost")], "logins.fillOnLoad": sys.argv[4] == "on", "logins.autoSignIn": ["localhost"] if sys.argv[4] == "auto" else []}, open(sys.argv[1],"w"))' "$TOQUE_SETTINGS_DIR/settings.json" "$P" "$HASH" "$1"; }
settings off
A="https://localhost:$P/login.html" B="https://127.0.0.1:$P"

export TOQUE_TEST_OUT="$TMP/twins" TOQUE_TEST_CODES="$TMP/codes" TOQUE_TEST_MESSAGES="$TMP/messages"
T open "$A" >/dev/null
check "signs in" "$(T signin)" "ada"
check "the page got its own password" "$(T text)" "got made-up-ada sent"
check "eval refuses once the page shows the password" "$(T eval 1)" "a password is filled in"
check "snapshot masks it" "$(T snapshot | grep -c made-up)" "0"

# The page is leaving for the other site, which has not answered: the address is already the other
# site's, the page is still this one.
T open "$A?away=$B/slow" >/dev/null & W=$!
sleep 1.5
check "a page on its way elsewhere gets nothing" "$(T signin)" "the page changed; nothing filled"
wait $W
check "no password reached it" "$(T text)" "nothing"

T open "$A?frame=$B/login.html" >/dev/null
check "another site's frame gets nothing" "$(T signin)" "no login form found"
check "nor is anything typed there" "$(T text --frame 1)" "nothing"

T open "$A?new" >/dev/null
check "a new password fills" "$(T password new eve)" "eve"
check "the page got it" "$(T text)" "got made-up-new"

T open "https://localhost:$P/login-kinds.html?formless" >/dev/null
check "no form: presses the button after the fields" "$(T signin ada)" "signed in as ada"
check "and not the page's first" "$(T text)" "sign in pressed"

# Two logins with one username are told apart, and never guessed between (hopper#1288).
check "twins have their own names" "$(cat "$TMP/twins")" "cat (twin.localhost, l4)"
T open "https://twin.localhost:$P/login.html" >/dev/null
check "a shared username is not guessed" "$(T signin cat)" "name one: l3"
check "the login named is the one filled" "$(T signin l4 >/dev/null; T text)" "got made-up-cat-2 sent"
# The password manager's own reason, after however long it asked (hopper#1515, hopper#2289).
T open "https://refused.localhost:$P/login.html" >/dev/null; T signin > "$TMP/refused" & W=$!; sleep 1
S0=$SECONDS; T url >/dev/null; check "Toque answers meanwhile" "$((SECONDS - S0 < 3))" "1"
wait $W; check "says why no password came" "$(cat "$TMP/refused")" "this build of Toque wasn't approved"
# A sign-up that looks like a sign-in (hopper#872).
T open "$A?plain" >/dev/null
check "password new needs the field named" "$(T password new fay)" "--field LOCATOR"
check "a named field that is no password field" "$(T password new fay --field '[name=email]')" "not a password field"
check "a named field fills" "$(T password new fay --field '#p')" "saved a new"
check "the page got that too" "$(T text)" "got made-up-new"

# Changing a password (hopper#942): the current one and the new one filled, saved, never sent, and put back.
K="https://localhost:$P/login-kinds.html"
T open "$K?vague" >/dev/null
check "change: two fields alike are not guessed between" "$(T password change ada)" "no change-password form"
T open "$K?change" >/dev/null
check "change: says how to put the old one back" "$(T password change ada)" "toque password change l1 --undo"
check "change: the page got old, new, new, and sent nothing" "$(T text)" "got made-up-ada / made-up-new / made-up-new"
T open "$A" >/dev/null; T signin ada >/dev/null; check "change: the new one signs in" "$(T text)" "got made-up-new sent"
T open "$A" >/dev/null; check "change: undone" "$(T password change ada --undo)" "has the earlier password"
T signin ada >/dev/null; check "change: the old one signs in again" "$(T text)" "got made-up-ada sent"

# Codes from messages (hopper#1928): only this site's own, never sent, never shown.
found() { check "code: $1" $'\n'"$(cat "$TMP/codes")"$'\n' $'\n'"$1=$2"$'\n'; }
for c in plain before halves prefix phone; do found $c "482913 true"; done
found far "4829 true"; for c in amount year nothing link old "bound elsewhere"; do found "$c" none; done
found "other site" "482913 false"; found bound "482913 true"; found posing "482913 false"
T open "https://shop.localhost:$P/login-kinds.html?code" >/dev/null
check "code: none yet" "$(T signin code fill)" "no code has come"
echo "A Bank|bank@bank.test|email|Your code is 111222" > "$TMP/messages"
check "code: another sender's is not filled" "$(T signin code fill)" "does not name this site"
check "code: nothing in the page" "$(T text)" "untouched"
{ sleep 2; echo "Shop|+15550100|text|Your Shop code is 482913" >> "$TMP/messages"; } &
said=$(T signin code --wait --timeout 20); check "code: waits for one" "$said" "a 6-digit code from Shop by text"
check "code: and does not print it" "$([[ "$said" != *482913* ]] && echo quiet)" "quiet"
check "code: filled" "$(T signin code fill)" "nothing submitted"
check "code: the page got it" "$(T text)" "got 482913"
check "code: not over what is there" "$(T signin code fill)" "no empty code field"

# Sites that sign in by themselves: only a sign-in form is ever sent.
T quit >/dev/null; sleep 1; settings auto
T open "$K?delete" >/dev/null; D=$(T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])'); T new "$K?invite" >/dev/null; sleep 2
check "automatic: a password that confirms deleting is left" "$(T text --tab "$D")" "untouched"
check "automatic: an invitation is left" "$(T text)" "untouched"
T new "$A" >/dev/null; sleep 2
check "automatic: a sign-in is sent" "$(T text)" "got made-up-ada sent"

T quit >/dev/null; sleep 1; settings on
T open "$B/login.html" >/dev/null; sleep 1.5
# The username as the page loads; the password at the user's first click or key (hopper#2577), never Claude's.
check "fills the username as the page loads" "$(T snapshot)" "bob"
check "and no password" "$([[ "$(T text)" != *made-up* ]] && echo none)" "none"
T click '#out' >/dev/null; sleep 0.5
check "nor at a click of Claude's" "$([[ "$(T text)" != *made-up* ]] && echo none)" "none"
T quit >/dev/null; sleep 1; export TOQUE_TEST_HAND=1   # from here a made click counts as the user's; a quit forgets that the site just filled
T open "$B/login.html" >/dev/null; sleep 1.5
check "still none before the user's" "$([[ "$(T text)" != *made-up* ]] && echo none)" "none"
T click '#out' >/dev/null; sleep 0.5
check "the password at the user's first click, and does not send" "$(T text | tail -1)" "got made-up-bob"
T quit >/dev/null; sleep 1; T open "$B/login.html?again" >/dev/null; sleep 1.5; T click button >/dev/null; sleep 0.5
check "a first click on Sign In finds it there" "$(T text)" "got made-up-bob sent"
T quit >/dev/null; sleep 1; T open "$B/login.html?key" >/dev/null; sleep 1.5; T key Enter >/dev/null; sleep 0.5
check "and so does Return" "$(T text)" "got made-up-bob sent"
unset TOQUE_TEST_HAND

# Toque's own logins, in the Mac's keychain: a made-up export goes in, and the item is this scratch copy's own.
T quit >/dev/null; sleep 1; settings off
cat > "$TMP/export.csv" <<'CSV'
Title,URL,Username,Password,Notes,OTPAuth
Local,https://localhost/,ada,from-the-keychain,,otpauth://totp/x?secret=GEZDGNBVGY3TQOJQ
Shop,https://login.example.co.uk/in,eve,shop-pass,"two
lines",
Pages,https://ada.github.io/,ada,pages-pass,,
Odd,https://example.com/,"a,b","p,""q"" r",,
No site,,ada,x,,
CSV
export TOQUE_TEST_LOGINS=keychain TOQUE_TEST_IMPORT="$TMP/export.csv" TOQUE_TEST_OUT="$TMP/said"
T open "$A" >/dev/null
said=$(cat "$TMP/said" 2>&1); has() { check "keychain: $1" "$said"$'\n' "$2"$'\n'; }
has "locked, it gives nothing" "locked=nil"
check "keychain: imports an export" "$said" "import=Imported(added: 4, same: 0, differ: 0, skipped: 1)"
check "keychain: a second import adds nothing" "$said" "again=Imported(added: 0, same: 4, differ: 0, skipped: 1)"
has "the login's own site" "localhost/ada=from-the-keychain"
has "another host of the same site" "shop.example.co.uk/eve=shop-pass"
has "not another site in co.uk" "other.co.uk/eve=nil"
has "a page someone else hosts beside it" "bob.github.io/ada=nil"
has "with www, commas and quotes" 'www.example.com/a,b=p,"q" r'
has "not a site that only looks alike" "example.com.evil.test/a,b=nil"
has "nor one that ends alike" "notexample.com/a,b=nil"
has "a sign-up leaves the site's other login" "sign-up apart=shop-pass"
has "a new password replaces the old" "changed=two"
check "keychain: which it keeps" "$said" 'old=["one"]'
has "forgets" "forgotten=nil"
has "a change by the login's id" "changed by id=changed"
has "a refused change put back" "put back=from-the-keychain"
check "keychain: and the refused one kept" "$said" 'and kept=["changed"]'
has "a one-time code" "code=6"
check "keychain: what it exports it can import" "$said" "round trip=Imported(added: 0, same: 5, differ: 0, skipped: 0)"
has "a password by the site's rules" "rules=true"
has "locks again" "locked again=nil"
check "keychain: signs in" "$(T signin)" "ada"
check "keychain: the page got it" "$(T text)" "got from-the-keychain sent"
check "keychain: the command line lists it" "$(T logins localhost)" "ada"
check "keychain: the list holds no password" "$(grep -c from-the-keychain "$TOQUE_HOME/logins.json")" "0"
check "keychain: the list is the user's alone" "$(stat -f %Lp "$TOQUE_HOME/logins.json")" "600"
check "keychain: sites see no passkeys" "$(T new "$A?plain" >/dev/null; T eval 'navigator.credentials.create.toString().includes("native") ? "none" : "shim"')" "none"
(( fails == 0 )) && echo "login-check: all passed" || { echo "login-check: $fails failed"; exit 1; }
