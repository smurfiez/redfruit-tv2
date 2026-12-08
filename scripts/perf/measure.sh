#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
#
# Sample SurfaceFlinger frame timing for the Flutter surface.
#
#   scripts/perf/measure.sh <label> [settle-seconds]
#
# Force motion on the device first (D-pad scroll the grid), then sample: a static
# screen measures nothing. The SurfaceFlinger ring buffer holds the last 127
# frames and mixes idle periods with active rendering; frames2.py segments on
# idle gaps > 250 ms and reports only the active stretches.
#
# `dumpsys gfxinfo` is useless here: Flutter renders into its own SurfaceView and
# HWUI records nothing, so it reports "Total frames rendered: 0".
set -eu

LBL=${1:?usage: measure.sh <label> [settle-seconds]}
SETTLE=${2:-0}
OUT=${RF_PERF_OUT:-/tmp/rf-perf}
SURFACE='SurfaceView - com.redfruit.tv2/com.redfruit.tv2.MainActivity#0'
HERE=${0:A:h}

mkdir -p "$OUT"
[[ "$SETTLE" == 0 ]] || sleep "$SETTLE"

adb shell dumpsys SurfaceFlinger --latency "'$SURFACE'" 2>/dev/null > "$OUT/lat-$LBL.txt"
echo "--- $LBL ---"
python3 "$HERE/frames2.py" "$OUT/lat-$LBL.txt"
