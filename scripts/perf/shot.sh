#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
#
# Capture a device screenshot as a readable PNG.
#
#   scripts/perf/shot.sh <name>
#
# `adb exec-out screencap -p` prepends a `Init wrapper sys mutex successfully.
# Pid:NNN` banner before the PNG magic bytes on this device, so piping straight
# to a file produces something no image viewer will open. Strip everything
# before the PNG signature.
set -eu

NAME=${1:?usage: shot.sh <name>}
OUT=${RF_PERF_OUT:-/tmp/rf-perf}
mkdir -p "$OUT"

adb exec-out screencap -p 2>/dev/null | python3 -c '
import sys
d = sys.stdin.buffer.read()
i = d.find(b"\x89PNG\r\n\x1a\n")
sys.stdout.buffer.write(d[i:] if i >= 0 else d)
' > "$OUT/$NAME.png"

echo "saved $OUT/$NAME.png ($(stat -f%z "$OUT/$NAME.png") bytes)"
