#!/bin/bash
# Put build/macplayer/UnityPlayer.app in place of the installed game, after testing it on the Air (native/tools/airsync.sh).
# Refuses while the game is open. Backs up the save and compares it; the previous app stays whole in aside/<time>-before-<build>.
set -eu
R=$(cd "$(dirname "$0")/../.." && pwd); L="$HOME/Library/Application Support"; M="$L/QuadrillionCarrots-Mac"; T=$(date +%Y%m%d-%H%M%S)
id=$(sed -n 's/.*"buildid"[^0-9]*\([0-9]*\).*/\1/p' "$R/game/steamapps/appmanifest_5152560.acf" | head -1); [ -n "$id" ] || { echo "no build id"; exit 2; }
if pgrep -x UnityPlayer >/dev/null; then echo "the game is open"; exit 9; fi
app="Quadrillion Carrots.app"; save="$M/home/Library/Application Support/OWN IT SOLUTIONS"; B="$L/QuadrillionCarrots-SaveBackups/$T-before-$id"
if [ "${1:-}" = --check ]; then diff -rq "$R/build/macplayer/UnityPlayer.app" "$M/$app" && for f in GameAssembly.dll baselib.dll; do cmp "$R/game/$f" "$M/data/$f"; done && echo "installed = build $id"; exit; fi
mkdir -p "$B"; cp -cR "$save" "$B/"; diff -r "$save" "$B/OWN IT SOLUTIONS"; echo "save backup: $B"
N="$M/new-$T"; mkdir -p "$N/data"; cp -R "$R/build/macplayer/UnityPlayer.app" "$N/$app"; cp "$R/game/GameAssembly.dll" "$R/game/baselib.dll" "$N/data/"
diff -rq "$R/build/macplayer/UnityPlayer.app" "$N/$app"
O="$M/aside/$T-before-$id"; mkdir -p "$O/data"
mv "$M/$app" "$O/"; mv "$M/data/GameAssembly.dll" "$M/data/baselib.dll" "$O/data/"
mv "$N/$app" "$M/"; mv "$N/data/"* "$M/data/"; rmdir "$N/data" "$N"
echo "installed build $id; previous one: $O"
