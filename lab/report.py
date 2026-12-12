"""Report per-condition results. Identical recordings can have different contexts."""

import json
import re
import sys
from collections import Counter
from statistics import median

with open(sys.argv[1]) as f:
    rows = json.load(f)
terms = {term for r in rows for term in r.get("expected", [])}
for mode in rows[0]["runs"]:
    counts = Counter()
    times = {}
    for row in rows:
        run = row["runs"][mode]
        counts["edits"] += run["errors"]
        counts["words"] += run["words"]
        if "ms" in run:
            times[row["audio"], tuple(row["hints"]) if mode == "context" else ()] = run[
                "ms"
            ]
        if "expected" not in row:
            continue
        words = set(re.findall(r"[A-Za-z0-9_]+", run["text"]))
        expected = set(row["expected"])
        counts["targets"] += len(expected)
        counts["exact"] += len(words & expected)
        counts["negative_clips"] += int(not expected)
        counts["false_positive_clips"] += int(not expected and bool(words & terms))
    if times:
        counts["median_ms"] = round(median(times.values()), 1)
    print(mode, dict(counts))
