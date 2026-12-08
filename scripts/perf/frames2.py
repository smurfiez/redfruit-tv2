#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Summarise a `dumpsys SurfaceFlinger --latency` dump.

Usage: frames2.py <latency-file>

The dump is `(desiredPresentTime, actualPresentTime, frameReadyTime)` triples
preceded by the refresh period. Intervals between consecutive `frameReadyTime`
values are the real frame cadence. The ring buffer mixes idle periods with
active rendering, so gaps longer than IDLE_MS are treated as idle and excluded —
without that an app which stopped rendering reports a nonsense "effective fps".

Rows whose actualPresentTime is the "never presented" sentinel (INT64_MAX) are
dropped.
"""
import statistics
import sys

IDLE_MS = 250.0  # gaps longer than this mean the app stopped rendering

if len(sys.argv) != 2:
    sys.exit("usage: frames2.py <latency-file>")

lines = [line.strip() for line in open(sys.argv[1]) if line.strip()]
period = int(lines[0])
rows = [tuple(int(x) for x in line.split("\t")) for line in lines[1:] if "\t" in line]
rows = [r for r in rows if len(r) == 3 and r[1] != 9223372036854775807]
ready = [r[2] for r in rows]
intervals = [(ready[i + 1] - ready[i]) / 1e6 for i in range(len(ready) - 1)]

runs, current = [], []
for interval in intervals:
    if interval > IDLE_MS:
        if len(current) >= 3:
            runs.append(current)
        current = []
    else:
        current.append(interval)
if len(current) >= 3:
    runs.append(current)

active = [x for run in runs for x in run]
budget = period / 1e6
print(
    f"refresh {period / 1e6:.2f}ms ({1e9 / period:.0f}Hz) | sampled {len(rows)} frames | "
    f"{len(runs)} active run(s), {len(active)} active intervals"
)
if not active:
    sys.exit("no active rendering detected")

ordered = sorted(active)
n = len(ordered)
p = lambda q: ordered[min(n - 1, int(q * n))]
print(
    f"active frame interval: mean={statistics.mean(active):.1f}ms p50={p(.5):.1f} "
    f"p90={p(.9):.1f} p99={p(.99):.1f} max={ordered[-1]:.1f}"
)
print(f"effective fps while active: {1000 / statistics.mean(active):.1f}")
over = [x for x in active if x > budget]
hitch = [x for x in active if x > budget * 2]
print(
    f"over {budget:.1f}ms budget: {len(over)}/{n} ({100 * len(over) / n:.0f}%)   "
    f"hitches >{budget * 2:.0f}ms: {len(hitch)}/{n} ({100 * len(hitch) / n:.0f}%)"
)
for index, run in enumerate(sorted(runs, key=len, reverse=True)[:6]):
    print(
        f"  run{index + 1}: {len(run)} frames, mean {statistics.mean(run):.1f}ms, "
        f"max {max(run):.1f}ms"
    )
