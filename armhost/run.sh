#!/bin/bash
# Run game/ on native arm64 Wine 11.10 + FEX (ARM64EC) + DXMT (D3D11 -> Metal). No Rosetta.
# Everything lives in build/fex (gitignored). First time: armhost/setup.sh
#   armhost/run.sh [extra unity args...]   run the game through steam/run.sh, muted (CARROTS_MUTE=0 for sound)
#   armhost/run.sh --wine <cmd...>         run any command in the isolated prefix
#   armhost/run.sh --kill                  stop everything running in the isolated prefix
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="${FEX_BUILD:-$ROOT/build/fex}"
R="${CARROTS_RUNTIME:-$B/runtime/install}"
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
# The game does not start without Steam, so playing goes through the Steam launcher.
export CARROTS_MUTE="${CARROTS_MUTE:-1}"
[ "$CARROTS_MUTE" = 0 ] && unset CARROTS_MUTE
exec "$ROOT/steam/run.sh" "$@"
