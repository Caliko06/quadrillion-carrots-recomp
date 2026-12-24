#!/bin/sh
# Install the native ARM64 port as "native/build/play/Quadrillion Carrots Nativo.app" and open it.
# No Steam client, account, license or network: the lifted runtime answers Steam calls in-process.
# Sound is on. Progress is kept in native/build/play/data/AppData, seeded once from build/save-backup if present.
#   native/play.sh           (env CARROTS_BUILD: build to install, default native/build/daisy)
#   native/play.sh --open    open the installed app without reinstalling
#   env CARROTS_MUTE=1       open it silenced (tests)
set -eu
R="$(cd "$(dirname "$0")/.." && pwd)"
B="${CARROTS_BUILD:-$R/native/build/daisy}"
P="$R/native/build/play"; APP="$P/Quadrillion Carrots Nativo.app"
pgrep -f '\.app/Contents/MacOS/Carrots' >/dev/null && { echo "el juego ya está abierto"; exit 3; }
if [ "${1:-}" != --open ] || [ ! -d "$APP" ]; then
  [ -x "$B/Carrots.app/Contents/MacOS/Carrots" ] || { echo "no hay build nativa en $B: corre native/build.sh"; exit 1; }
  mkdir -p "$P/data" "$P/learn"
  # the game's files are linked, not copied; what the game writes (AppData, registry, logs) stays in $P/data
  for f in "$R/game"/*; do case "$f" in *.exe|*/steamapps) ;; *) ln -sfn "$f" "$P/data/${f##*/}" ;; esac; done
  cp -Rn "$B/learn/." "$P/learn/" 2>/dev/null || true   # Metal shaders already rewritten by earlier runs
  SAVE="$P/data/AppData/OWN IT SOLUTIONS/Quadrillion Carrots"
  if [ ! -d "$SAVE/Game" ]; then
    S="$R/build/save-backup"
    if [ -d "$S/Game" ]; then mkdir -p "$SAVE" && cp -R "$S/Game" "$S/Platform" "$SAVE/" && echo "partida copiada de: $S"; else mkdir -p "$SAVE"; fi
  fi
  rm -rf "$APP"; cp -c -R "$B/Carrots.app" "$APP"
  mkdir -p "$APP/Contents/Resources"; printf '%s\n' "$P" > "$APP/Contents/Resources/daisy-root"
  I="$APP/Contents/Info.plist"
  cp "$R/Quadrillion Carrots.app/Contents/Resources/QuadrillionCarrots.icns" "$APP/Contents/Resources/" 2>/dev/null &&
    plutil -replace CFBundleIconFile -string QuadrillionCarrots "$I"
  plutil -replace CFBundleName -string "Quadrillion Carrots" "$I"
  plutil -replace CFBundleIdentifier -string local.quadrillion-carrots.native "$I"
  plutil -replace LSApplicationCategoryType -string public.app-category.games "$I"
  plutil -replace LSSupportsGameMode -bool YES "$I"
  plutil -replace LSEnvironment -json "{\"W64_LEARN_DIR\":\"$P/learn\",\"CARROTS_STEAM_OFFLINE\":\"1\",\"W64_NOALERT\":\"1\",\"W64_ARGS\":\"-force-d3d11,-logFile,C:\\\\daisy\\\\Player.log\"}" "$I"
  codesign -s - -f "$APP" && codesign -v "$APP"
fi
open ${CARROTS_MUTE:+--env W64_MUTE=1} "$APP"
