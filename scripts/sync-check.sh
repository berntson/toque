#!/bin/zsh
# Syncing's merging, without iCloud (docs/SYNC.md): three made-up devices change bookmarks, site choices and
# history in any order, some away for a while, and must all end the same, with nothing lost and nothing
# forgotten left behind (test/sync/main.swift). Builds it with BrowserCore's own sources, about 20 seconds.
#   scripts/sync-check.sh [ROUNDS] [STEPS]      TRIAL=SEED runs that one alone
set -euo pipefail
cd "${0:A:h}/.."
out="${TOQUE_SYNC_BUILD:-$HOME/Library/Caches/ToqueBuild/sync-trial}"; mkdir -p "$out"
TMP="$(mktemp -d /tmp/toque-sync.XXXXXX)"; trap 'rm -rf "$TMP"' EXIT
export TOQUE_HOME="$TMP/home"
src=(Sources/BrowserCore/**/*.swift test/sync/main.swift)
if [[ ! -x $out/sync-trial || -n "$(find $src -newer "$out/sync-trial" | head -1)" ]]; then
  swiftc -O -whole-module-optimization -swift-version 5 $src -lsqlite3 -o "$out/sync-trial" 2> "$out/log" || { grep error: "$out/log" | head; exit 1; }
fi
if [[ -n "${TRIAL:-}" ]]; then "$out/sync-trial" $TRIAL 1 ${2:-300}; exit; fi
rounds=${1:-80} pids=()
for k in 0 1 2 3; do "$out/sync-trial" $((k * 100000 + 1)) $((rounds / 4)) ${2:-300} & pids+=($!); done
bad=0; for p in $pids; do wait $p || bad=1; done
(( bad == 0 )) && echo "sync-check: all passed" || { echo "sync-check: failed"; exit 1; }
