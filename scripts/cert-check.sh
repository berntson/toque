#!/bin/zsh
# A site with a self-signed certificate, in a scratch instance of the build: refused by default,
# opened only with its exact certificate on the chosen list, and that list closed to `toque`.
# The sheet that adds to the list needs the user's click, so this script seeds the list by hand.
# Needs a build (scripts/build.sh). Cleans up after itself.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-cert.XXXXXX)"
export TOQUE_HOME="$TMP/home"
export TOQUE_SETTINGS_DIR="$TMP/settings"
mkdir -p "$TOQUE_HOME" "$TOQUE_SETTINGS_DIR"
unset TOQUE_APP
T() { "$ROOT/bin/toque" "$@"; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; fails=$((fails + 1)); fi; }
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
echo '<title>Reached</title><p>device page</p>' > "$TMP/index.html"
python3 -c '
import http.server, ssl, sys, os
os.chdir(sys.argv[3])
s = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[4])), http.server.SimpleHTTPRequestHandler)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[1], sys.argv[2])
s.socket = c.wrap_socket(s.socket, server_side=True); s.serve_forever()
' "$TMP/cert.pem" "$TMP/key.pem" "$TMP" "$P" 2>/dev/null &
S=$!
HASH=$(openssl x509 -in "$TMP/cert.pem" -outform der | shasum -a 256 | cut -d' ' -f1)
cleanup() {
  T quit >/dev/null 2>&1
  kill $S 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
sleep 0.5
URL="https://localhost:$P/index.html"

T open "$URL" >/dev/null 2>&1
check "refused by default" "$(T text)" "Can't open this page"
check "toque can't add to the list" "$(T settings set security.chosenCertificates "[\"localhost:$P $HASH\"]" 2>&1)" "only in the settings window"
check "toque didn't add to the list" "$(T settings get security.chosenCertificates 2>&1)" "[]"

T quit >/dev/null 2>&1; sleep 1
seed() { python3 -c 'import json,sys; json.dump({"security.chosenCertificates":[sys.argv[2]]}, open(sys.argv[1],"w"))' "$TOQUE_SETTINGS_DIR/settings.json" "$1"; }
seed "localhost:$P 0000000000000000000000000000000000000000000000000000000000000000"
T open "$URL" >/dev/null 2>&1
check "another certificate's entry is refused" "$(T text)" "Can't open this page"

T quit >/dev/null 2>&1; sleep 1
seed "localhost:$P $HASH"
T open "$URL" >/dev/null 2>&1
check "the chosen certificate opens" "$(T text)" "device page"

T quit >/dev/null 2>&1; sleep 1
seed "localhost:1 $HASH"
T open "$URL" >/dev/null 2>&1
check "the same certificate on another port is refused" "$(T text)" "Can't open this page"

echo; [[ $fails == 0 ]] && echo "all passed" || { echo "$fails failed"; exit 1; }
