#!/bin/zsh
# Identity-number fills (hopper#2087), the page half: which fields ask for a number, that a login
# form's password is never taken for one, and how a number is typed (dashes or digits, the confirm
# field, three boxes). Runs the app's own scripts (IdentityFill.swift, SignIn.swift) in a scratch
# instance on test/identity.html with a made-up number. The password manager's half (its Touch ID dialog, the
# real click on the offer) is the user's; nothing here asks it for anything.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-id.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP
T() { "$ROOT/bin/toque" "$@"; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }
cp test/identity.html "$TMP/"
PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server "$PORT" --bind 127.0.0.1 -d "$TMP" >/dev/null 2>&1 & S=$!
cleanup() {
  T quit >/dev/null 2>&1
  kill $S 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
# The scripts as the app has them.
JS=$(python3 - "$ROOT" <<'PY'
import re, sys
src = open(sys.argv[1] + '/Sources/ToqueApp/Logins/IdentityFill.swift').read() + open(sys.argv[1] + '/Sources/ToqueApp/Logins/SignIn.swift').read()
grab = lambda name: re.search(r'let ' + name + r' = (?:idFieldJS \+ secretFieldsJS \+ )?#"""\n(.*?)\n"""#', src, re.S).group(1)
print(grab('secretFieldsJS') + '\n' + grab('idFieldJS') + '\n' + grab('idFillJS') + '\n' + grab('loginFormJS'))
PY
)
run() { T eval "$JS
$1"; }
T open "http://localhost:$PORT/identity.html" >/dev/null || { echo "FAIL  open"; exit 1; }
check "asks for a number" "$(run "return ['first','ssn','ssn2','tin','a','b','c','email','ssnpw','pw'].map(i => i + '=' + idField(document.getElementById(i))).join(' ')")" \
  "first=false ssn=true ssn2=true tin=true a=true b=true c=true email=false ssnpw=true pw=false"
check "kinds" "$(run "return ['ssn','tin','a'].map(i => idKind(document.getElementById(i))).join(',')")" "SSN,,SSN"
check "login password is not the SSN" "$(run "return findLogin().password.id")" "pw"
check "dashed, with its confirmation" "$(run "document.getElementById('ssn').focus(); return fillIdentity('000-12-3456', 'SSN') + ' ' + document.getElementById('ssn').value + ' ' + document.getElementById('ssn2').value")" \
  "Filled with its confirmation; not sent 000-12-3456 000-12-3456"
check "nine digits where that fits" "$(run "document.getElementById('tin').focus(); return fillIdentity('000-12-3456', 'SSN') + ' ' + document.getElementById('tin').value")" "Filled; not sent 000123456"
check "three boxes" "$(run "document.getElementById('a').focus(); fillIdentity('000-12-3456', 'SSN'); return ['a','b','c'].map(i => document.getElementById(i).value).join('|')")" "000|12|3456"
check "no field focused" "$(run "document.getElementById('first').focus(); return fillIdentity('000-12-3456', 'SSN')")" "nothing filled"
check "no command fills one" "$(T help 2>&1 | grep -ciE 'identity|ssn')" "0"
(( fails == 0 )) && echo "identity-check: all passed" || { echo "identity-check: $fails failed"; exit 1; }
