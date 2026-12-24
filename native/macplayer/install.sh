#!/bin/bash
# Put build/macplayer/UnityPlayer.app in place of an existing installation in
# ~/Library/Application Support/QuadrillionCarrots-Mac (see native/macplayer/shortcut.c).
# For a fresh install into native/build/mac use native/mac.sh instead.
# Refuses while the game is open. Backs up the save and compares it; the previous app stays whole in aside/<time>-before-<build>.
set -eu
R=$(cd "$(dirname "$0")/../.." && pwd); L="$HOME/Library/Application Support"; M="$L/QuadrillionCarrots-Mac"; T=$(date +%Y%m%d-%H%M%S)
app="Quadrillion Carrots.app"
# A build id is only a label for the backup folder; no Steam manifest is needed.
id=${CARROTS_BUILD_ID:-}
if [ -z "$id" ] && [ -f "$R/game/steamapps/appmanifest_5152560.acf" ]; then
  id=$(sed -n 's/.*"buildid"[^0-9]*\([0-9]*\).*/\1/p' "$R/game/steamapps/appmanifest_5152560.acf" | head -1)
fi
[ -n "$id" ] || id="local-$(md5 -q "$R/game/GameAssembly.dll" 2>/dev/null | cut -c1-8)"
if pgrep -x UnityPlayer >/dev/null; then echo "the game is open"; exit 9; fi
save="$M/home/Library/Application Support/OWN IT SOLUTIONS"; B="$L/QuadrillionCarrots-SaveBackups/$T-before-$id"
if [ "${1:-}" = --check ]; then diff -rq "$R/build/macplayer/UnityPlayer.app" "$M/$app" && for f in GameAssembly.dll baselib.dll; do cmp "$R/game/$f" "$M/data/$f"; done && echo "installed = build $id"; exit; fi
if [ ! -d "$M/$app" ]; then echo "no installed app at $M/$app; use native/mac.sh for a fresh install" >&2; exit 2; fi
if [ -d "$save" ]; then mkdir -p "$B"; cp -cR "$save" "$B/"; diff -r "$save" "$B/OWN IT SOLUTIONS"; echo "save backup: $B"; fi
N="$M/new-$T"; mkdir -p "$N/data"; cp -R "$R/build/macplayer/UnityPlayer.app" "$N/$app"; cp "$R/game/GameAssembly.dll" "$R/game/baselib.dll" "$N/data/"
diff -rq "$R/build/macplayer/UnityPlayer.app" "$N/$app"
O="$M/aside/$T-before-$id"; mkdir -p "$O/data"
mv "$M/$app" "$O/"; mv "$M/data/GameAssembly.dll" "$M/data/baselib.dll" "$O/data/"
mv "$N/$app" "$M/"; mv "$N/data/"* "$M/data/"; rmdir "$N/data" "$N"
echo "installed build $id; previous one: $O"
