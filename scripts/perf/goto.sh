#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
#
# D-pad navigate to a tab and screenshot it.
#
#   scripts/perf/goto.sh <tab 0=Home 1=Discover 2=Rankings 3=Search 4=Library 5=Account 6=Settings> [name] [up-presses]
#
# Focus starts wherever the previous screen left it, often several grid rows
# down, so a single UP does not reach the nav bar. Press UP `up-presses` times
# (default 8); extra presses are harmless once focus is already on the nav bar.
set -eu

N=${1:?usage: goto.sh <tab index> [name] [up-presses]}
NAME=${2:-tab$N}
UPS=${3:-8}
HERE=${0:A:h}

for _ in $(seq 1 "$UPS"); do
  adb shell input keyevent 19 >/dev/null 2>&1 # UP
  sleep 0.25
done
sleep 0.4

for _ in $(seq 1 "$N"); do
  adb shell input keyevent 22 >/dev/null 2>&1 # RIGHT
  sleep 0.35
done

adb shell input keyevent 66 >/dev/null 2>&1 # ENTER
sleep 3
"$HERE/shot.sh" "$NAME"
