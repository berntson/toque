#!/bin/zsh
# Downloads a page starts by itself (hopper#2579), in a scratch instance of the build: the user is asked once for each
# site, and never about a file clicked for, an address opened, or Claude's tabs. A command's tab counts as Claude's for
# 8 seconds, so everything here happens 12 seconds in. A scratch window shows for a few seconds.
# Needs a build (scripts/build.sh). Cleans up after itself.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-files.XXXXXX)"
# Made clicks count as the user's here, and the question is answered yes for localhost, no for any other site.
export TOQUE_HOME="$TMP/home" TOQUE_TEST_HAND=1 TOQUE_TEST_ANSWER=localhost
unset TOQUE_SETTINGS_DIR TOQUE_APP TOQUE_CACHE
mkdir -p "$TOQUE_HOME/cache"
T() { "$ROOT/bin/toque" "$@" 2>&1; }
fails=0
check() { if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '${2:0:300}'"; fails=$((fails + 1)); fi; }
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -I -c '
import http.server, sys, time
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        path, _, q = self.path.partition("?")
        if path.endswith(".bin"):
            if q == "slow": time.sleep(12)
            body, kind = b"made up", "application/octet-stream"
        else:   # /page?goes=FILE goes there by itself; ?clicks=FILE clicks a download link; ?link=ADDRESS has one to click
            how, _, to = q.partition("=")
            act = {"goes": "setTimeout(() => location = \"/" + to + "\", 12000)", "clicks": "setTimeout(() => a.click(), 12000)"}.get(how, "")
            body, kind = ("<!doctype html><title>Page</title><a id=a href=\"/" + to + "\"" + (" download" if how == "clicks" else "") + ">x</a><script>" + act + "</script>").encode(), "text/html"
        self.send_response(200); self.send_header("Content-Type", kind); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
' "$P" 2>/dev/null & S=$!
cleanup() {
  T quit >/dev/null
  kill $S 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
trap cleanup EXIT
sleep 0.5
U="http://localhost:$P"
T settings set blocking.enabled false >/dev/null; T site 127.0.0.1 downloads allow >/dev/null
tab() { T new "$@" --note check >/dev/null; T ghost on >/dev/null; T where --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tab"])'; }
ASKS=$(tab "$U/page?goes=asks.bin" --for user); NO=$(tab "http://no.localhost:$P/page?goes=no.bin" --for user); LINK=$(tab "$U/page?clicks=link.bin" --for user)
tab "http://127.0.0.1:$P/page?goes=allowed.bin" --for user >/dev/null
tab "$U/page?goes=claude.bin" >/dev/null
tab "$U/page?link=clicked.bin?slow" --for user >/dev/null; T click '#a' --no-wait >/dev/null
T new "$U/typed.bin?slow" --for user --note check >/dev/null &
sleep 15
F="$TOQUE_HOME/downloads"; got() { ls "$F" 2>/dev/null | tr '\n' ' '; }
have="$(got)"
check "a site that was allowed saves" "$have" "allowed.bin"
check "one of Claude's tabs does" "$have" "claude.bin"
check "a file the user clicked for, from a slow server" "$have" "clicked.bin"
check "an address that turns out to be a file" "$have" "typed.bin"
check "a page that goes to a file by itself waits, and so does one that clicks its own link" "$([[ "$have" != *asks.bin* && "$have" != *no.bin* && "$have" != *link.bin* ]] && echo waits)" "waits"
T show --tab "$NO" >/dev/null; sleep 5   # the question may take 3 s to come up, and is answered a second later
check "a no: nothing saved" "$([[ "$(got)" != *no.bin* ]] && echo none)" "none"
check "and not kept for good" "$([[ "$(T site no.localhost)" != *downloads* ]] && echo unset)" "unset"
came() { for _ in {1..30}; do [[ "$(got)" == *$1* ]] && break; sleep 0.25; done; got; }
T show --tab "$ASKS" >/dev/null
check "a yes: saved" "$(came asks.bin)" "asks.bin"
check "and kept for the site" "$(T site localhost)" "downloads"
T show --tab "$LINK" >/dev/null
check "not asked again in another tab" "$(came link.bin)" "link.bin"
# A page's question does not keep the app from quitting (hopper#2606). maybe.localhost is asked about, with nobody to answer.
T quit >/dev/null; sleep 1; unset TOQUE_TEST_ANSWER
T site localhost downloads ask >/dev/null   # its yes covers its subdomains
ASKS=$(tab "http://maybe.localhost:$P/page?goes=maybe.bin" --for user); sleep 13; T show --tab "$ASKS" >/dev/null; sleep 4
[[ -n "${PICTURE:-}" ]] && screencapture -x "$PICTURE"
APP=$(pgrep -f "$ROOT/build-mac.noindex/Toque.app/Contents/MacOS/Toque" | while read -r i; do ps -Eww -o command= -p $i | grep -q "TOQUE_HOME=$TOQUE_HOME" && echo $i; done)
check "the question is up" "$([[ "$(got)" != *maybe.bin* ]] && T tabs | grep -c maybe)" "1"
T quit >/dev/null; for _ in {1..20}; do kill -0 ${APP:-0} 2>/dev/null || break; sleep 0.25; done
check "quits past the question" "$([[ -n "$APP" ]] && ! kill -0 $APP 2>/dev/null && echo gone)" "gone"
(( fails == 0 )) || { echo "$fails failed"; exit 1; }
echo "files-check: all ok"
