#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
#
# Back to the tab shell, walk the D-pad to a tab and screenshot it.
#
#   scripts/perf/tour.sh <tab index> <name> [up-presses]
#
# Same UP caveat as goto.sh: the number of UP presses needed depends on how deep
# in a grid the focus was. The default of 8 covers the deepest rows on the
# 1280x720 layout; pass a third argument when a screen needs more.
set -eu

N=${1:?usage: tour.sh <tab index> <name> [up-presses]}
NAME=${2:?usage: tour.sh <tab index> <name> [up-presses]}
UPS=${3:-8}
HERE=${0:A:h}

adb shell input keyevent 4 >/dev/null 2>&1 # BACK -> tab shell
sleep 1.5

for _ in $(seq 1 "$UPS"); do
  adb shell input keyevent 19 >/dev/null 2>&1 # UP
  sleep 0.2
done
sleep 0.4

for _ in $(seq 1 "$N"); do
  adb shell input keyevent 22 >/dev/null 2>&1 # RIGHT
  sleep 0.3
done

adb shell input keyevent 66 >/dev/null 2>&1 # ENTER
sleep 3.5
"$HERE/shot.sh" "$NAME"
