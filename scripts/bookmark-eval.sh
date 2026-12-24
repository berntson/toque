#!/bin/zsh
# Measures `toque bookmarks find` on the made-up bookmarks and loose queries in
# test/bookmark-search.json, in a temporary data folder (TOQUE_HOME), never the user's bookmarks.
# Prints each query's rank of the first wanted bookmark, then top-1, top-3 and mean reciprocal rank.
# Extra arguments go to `bookmarks find` (e.g. --rerank off). Usage: scripts/bookmark-eval.sh [-v] [FLAGS…]
set -uo pipefail
cd "${0:A:h}/.."
verbose=no; [[ "${1:-}" == "-v" ]] && { verbose=yes; shift; }
export TOQUE_HOME="$(mktemp -d)"
trap 'rm -rf "$TOQUE_HOME"' EXIT
TOQUE=${TOQUE:-toque}
python3 - "$TOQUE" "$verbose" "$@" <<'EOF'
import json, subprocess, sys
toque, verbose, flags = sys.argv[1], sys.argv[2] == "yes", sys.argv[3:]
data = json.load(open("test/bookmark-search.json"))
def run(*a): return subprocess.run([toque, *a], capture_output=True, text=True, check=True).stdout
ids = {}
for b in data["bookmarks"] + data["distractors"]:
    args = ["bookmarks", "add", b["url"], "--title", b["title"], "--json"]
    if b.get("tags"): args += ["--tags", ",".join(b["tags"])]
    if b.get("note"): args += ["--note", b["note"]]
    new = json.loads(run(*args))["id"]
    ids[new] = b.get("id", 0)
    if b.get("summary"): run("bookmarks", "edit", str(new), "--summary", b["summary"])
top1 = top3 = rr = 0.0
for q in data["queries"]:
    hits = [ids[r["id"]] for r in json.loads(run("bookmarks", "find", q["q"], "--limit", "10", "--json", *flags))]
    ranks = [hits.index(w) + 1 for w in q["want"] if w in hits]
    rank = min(ranks) if ranks else None
    top1 += rank == 1; top3 += bool(rank and rank <= 3); rr += 1 / rank if rank else 0
    if verbose or rank != 1:
        print(f"{rank or '-':>3}  {q['q']}  (got {hits[:3]}, want {q['want']})")
n = len(data["queries"])
print(f"top-1 {int(top1)}/{n}  top-3 {int(top3)}/{n}  MRR {rr / n:.2f}")
EOF
