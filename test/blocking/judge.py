"""Compares what the page found with what was expected."""
import json, sys
want, text = json.load(open(sys.argv[1])), sys.stdin.read().strip()
try: got = json.loads(text[text.index("{"):]); got = json.loads(got) if isinstance(got, str) else got
except ValueError: sys.exit("FAIL  the page gave no results: " + text[:300])
bad = 0
for k, v in want.items():
    if got.get(k) != v: bad += 1; print(f"FAIL  {k}: wanted {v!r}, got {got.get(k)!r}")
print(f"blocking-check: {len(want) - bad} of {len(want)} ok"); sys.exit(bad > 0)
