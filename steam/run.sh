#!/bin/bash
# Run game/ on armhost with the real macOS Steam client behind steam_api64.dll.
# Steam must be open and logged in to the account that owns 5152560.
#   steam/run.sh [unity args...]   play
#   steam/run.sh --probe           SteamAPI_InitFlat against the live client, no game
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/build/steam"; G="$ROOT/game"
if [ -x "$ROOT/build/slim/runtime/bin/wine" ]; then  # armhost/slim.sh: the same program files, without symbols
  export CARROTS_RUNTIME="$ROOT/build/slim/runtime"; S="$ROOT/build/slim/steam"; G="$ROOT/build/slim/game"
fi
export SteamAppId=5152560 SteamGameId=5152560
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS"
export WINEDLLPATH="$S/wine"
cd "$G"
if [ "$1" = "--probe" ]; then
  exec "$ROOT/armhost/run.sh" --wine "$S/steamhost.exe" --probe 'Quadrillion_Carrots_Data\Plugins\x86_64\steam_api64.dll'
fi
exec "$ROOT/armhost/run.sh" --wine "$S/steamhost.exe" -- "Z:$G/Quadrillion_Carrots.exe" -logFile "Z:$ROOT/build/fex/Player.log" \
  -force-d3d11 "$@"   # D3D11 is what DXMT implements; display mode comes from the game's own settings
