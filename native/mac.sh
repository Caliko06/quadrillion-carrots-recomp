#!/bin/sh
# Install the Mac player port (native/macplayer, built by build.py) as "native/build/mac/Quadrillion Carrots.app" and open it.
# Needs Steam for macOS running with the owner account. Sound is on. Save: native/build/mac/home, seeded once from the newest earlier save.
# Every session is recorded in native/build/mac/sessions (native/macplayer/session.py reads it).
# With the game open, --install leaves the new version ready and the next start (mac.sh or mac.sh --open) puts it in place.
#   native/mac.sh            install and open        --open   open what is installed        --install   do not open
set -eu
R="$(cd "$(dirname "$0")/.." && pwd)"; B="$R/build/macplayer"; P="$R/native/build/mac"; APP="$P/Quadrillion Carrots.app"
pgrep -x steam_osx >/dev/null || { echo "Abre Steam primero"; exit 1; }
NEXT="$P/next.app"; BUSY=; pgrep -x UnityPlayer >/dev/null && BUSY=1
[ -n "$BUSY" ] && [ "${1:-}" != --install ] && { echo "el juego ya está abierto"; exit 3; }
[ -z "$BUSY" ] && [ -d "$NEXT" ] && { rm -rf "$P/Quadrillion Carrots.app"; mv "$NEXT" "$APP"; }
if [ "${1:-}" != --open ] || [ ! -d "$APP" ]; then
  [ -x "$B/UnityPlayer.app/Contents/MacOS/Carrots" ] || { echo "falta build/macplayer: corre native/macplayer/build.py --urp"; exit 1; }
  SAVE="$P/home/Library/Application Support/OWN IT SOLUTIONS/Quadrillion Carrots"
  mkdir -p "$P/data" "$P/home/Library/Logs"
  if [ ! -d "$SAVE/Game" ]; then 
    G="OWN IT SOLUTIONS/Quadrillion Carrots"; from="$R/build/save-backup"
    for d in "$R/build/fex/prefix/drive_c/users/$USER/AppData/LocalLow/$G" "$R/native/build/play/data/AppData/$G"; do
      [ "$d/Game/World.bin" -nt "$from/Game/World.bin" ] && from="$d"; done
    mkdir -p "$SAVE"; cp -R "$from/Game" "$from/Platform" "$SAVE/"; echo "partida copiada de: $from"; fi
  rm -rf "$P/next.app"; cp -cR "$B/UnityPlayer.app" "$NEXT"
  codesign -s - -f "$NEXT/Contents/Frameworks/Startup.dylib" "$NEXT" 2>/dev/null; codesign -v "$NEXT"
  [ -n "$BUSY" ] && { echo "lista: entra en cuanto cierres el juego y lo abras con native/mac.sh --open"; exit 0; }
  rm -rf "$P/Quadrillion Carrots.app"; mv "$NEXT" "$APP"
  cp -c "$R/game/GameAssembly.dll" "$R/game/baselib.dll" "$P/data/"
  ln -sfn "$APP/Contents/Resources/Data" "$P/data/Quadrillion_Carrots_Data"
fi
[ "${1:-}" = --install ] || open ${CARROTS_MUTE:+--env W64_MUTE=1} "$APP"
