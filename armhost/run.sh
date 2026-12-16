#!/bin/bash
# Run game/ on native arm64 Wine 11.10 + FEX (ARM64EC) + DXMT (D3D11 -> Metal). No Rosetta.
# Everything lives in build/fex (gitignored). First time: armhost/setup.sh
#   armhost/run.sh [extra unity args...]   run the game, muted, windowed
#   armhost/run.sh --wine <cmd...>         run any command in the isolated prefix
#   armhost/run.sh --kill                  stop everything running in the isolated prefix
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="${FEX_BUILD:-$ROOT/build/fex}"
R="$B/runtime/install"
export WINEPREFIX="$B/prefix"
export WINEARM64ECEMU=1
export WINEDEBUG="${WINEDEBUG:--all,err+all}"
export DXMT_LOG_PATH="${DXMT_LOG_PATH:-none}"
export PATH="$R/bin:$PATH"
export DYLD_FALLBACK_LIBRARY_PATH="$B/dylibs:/opt/homebrew/lib:/usr/lib"
export DYLD_INSERT_LIBRARIES="$B/dxmt/shim.dylib"
case "$1" in
  --wine) shift; exec "$R/bin/wine" "$@" ;;
  --kill) exec "$R/bin/wineserver" -k ;;
esac
cd "$ROOT/game"
exec "$R/bin/wine" Quadrillion_Carrots.exe -logFile "Z:$B/Player.log" \
  -force-d3d11 -screen-fullscreen 0 -screen-width 960 -screen-height 540 "$@"
