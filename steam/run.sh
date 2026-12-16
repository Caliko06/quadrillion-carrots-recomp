#!/bin/bash
# Run game/ on armhost with the real macOS Steam client behind steam_api64.dll.
# Steam must be open and logged in to the account that owns 5152560.
#   steam/run.sh [unity args...]   play
#   steam/run.sh --probe           SteamAPI_InitFlat against the live client, no game
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/build/steam"
export SteamAppId=5152560 SteamGameId=5152560
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS"
export WINEDLLPATH="$S/wine"
cd "$ROOT/game"
if [ "$1" = "--probe" ]; then
  exec "$ROOT/armhost/run.sh" --wine "$S/steamhost.exe" --probe 'Quadrillion_Carrots_Data\Plugins\x86_64\steam_api64.dll'
fi
exec "$ROOT/armhost/run.sh" --wine "$S/steamhost.exe" -- "Z:$ROOT/game/Quadrillion_Carrots.exe" -logFile "Z:$ROOT/build/fex/Player.log" \
  -force-d3d11 "$@"   # D3D11 is what DXMT implements; display mode comes from the game's own settings
