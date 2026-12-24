#!/bin/zsh
# Ad blocking end to end, with made-up lists and a page of its own, in a scratch instance of the build:
# requests, hiding, smart hiding and scriptlets. Nothing is downloaded. Cleans up after itself.
set -uo pipefail
cd "${0:A:h}/.."
ROOT="$PWD"
TMP="$(mktemp -d /tmp/toque-blocking.XXXXXX)"
export TOQUE_HOME="$TMP/home"
unset TOQUE_SETTINGS_DIR TOQUE_APP TOQUE_CACHE
T() { "$ROOT/bin/toque" "$@" 2>&1; }
mkdir -p "$TMP/www" "$TOQUE_HOME/cache/lists"
for id in $(sed -n 's/^ *List(id: "\([^"]*\)".*/\1/p' Sources/BrowserCore/Blocking/Blocklists.swift); do
  echo '! made up' > "$TOQUE_HOME/cache/lists/$id.txt"
done
P=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -I test/blocking/make.py "$TMP" "$P"
python3 -I test/blocking/serve.py "$P" "$TMP/www" >/dev/null 2>&1 & S=$!
cleanup() {
  T quit >/dev/null
  kill $S 2>/dev/null
  store=$(python3 -c 'import hashlib, sys, uuid; b = bytearray(hashlib.sha256(("scratch:" + sys.argv[1]).encode()).digest()[:16]); b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80; print(uuid.UUID(bytes=bytes(b)))' "$TOQUE_HOME")
  rm -rf "$HOME/Library/WebKit/net.berntson.agent-browser/WebsiteDataStore/$store" "$TMP"
}
[[ -n "${KEEP:-}" ]] && cp -R "$TMP" "$KEEP"
trap cleanup EXIT
T lists convert --skipped | sed 's/^/skipped  /'
T settings set dark.mode off >/dev/null
T new "http://localhost:$P/" >/dev/null
for i in {1..40}; do [[ "$(T eval 'fetch("/ads/ready.js").then(() => "no", () => "yes")')" == *yes* ]] && break; sleep 0.25; done
T reload >/dev/null
for i in {1..40}; do out="$(T eval 'window.results ? JSON.stringify(results) : ""')"; [[ -n "$out" ]] && break; sleep 0.25; done
print -r -- "$out" | python3 -I test/blocking/judge.py "$TMP/expect.json"
