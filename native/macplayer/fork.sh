#!/bin/bash
# A private copy of the whole Mac port to experiment in: native/macplayer/fork.sh <name>  ->  build/lab/<name>
# Same layout as the repository, so every script runs unchanged from there. Copy-on-write: it costs almost no disk.
# The game, the original Unity player and the test lock are shared (one game at a time on this machine).
set -eu
R="$(cd "$(dirname "$0")/../.." && pwd)"; L="$R/build/lab/${1:?name}"; M="$L/build/macplayer"
[ ! -e "$L" ] || { echo "$L already exists"; exit 1; }
mkdir -p "$M" "$L/native"
for d in macplayer shaders tools; do cp -cR "$R/native/$d" "$L/native/"; done
mkdir -p "$L/armhost"; cp -cR "$R/armhost/perf" "$R/armhost/tools" "$L/armhost/"
ln -s "$R/native/build" "$L/native/build"; ln -s "$R/game" "$L/game"; ln -s "$R/Quadrillion Carrots.app" "$L/Quadrillion Carrots.app"
for d in shaders tools testruns unity-mac daisy-src save-backup; do ln -s "$R/build/$d" "$L/build/$d"; done
for f in UnityPlayer.app obj src data home stock modules.c api.inc exports signatures.inc window ginput passprof.dylib syms.pkl dis.py; do
  cp -cR "$R/build/macplayer/$f" "$M/"; done
ln -sfn "$M/UnityPlayer.app/Contents/Resources/Data" "$M/data/Quadrillion_Carrots_Data"
ln -s "$R/build/macplayer/unity.asm" "$M/unity.asm"
echo "$L"
