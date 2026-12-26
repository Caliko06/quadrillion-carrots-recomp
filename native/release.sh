#!/bin/bash
# End-user release artifact: ONE self-contained, signed, double-clickable app inside a compressed DMG.
#   native/release.sh [--skip-dmg]
# The app carries its own game data (Contents/Resources/Game: the lifted runtime reads GameAssembly.dll,
# baselib.dll and Quadrillion_Carrots_Data -> ../Data) and writes saves, logs, sessions and learnt shaders to
# ~/Library/Application Support/QuadrillionCarrots-Mac. It runs from anywhere (Downloads, /Applications, a
# read-only DMG, App Translocation), with no repo, no game/ folder, no Steam and no network.
# Output: build/release/QuadrillionCarrots-macOS-arm64.dmg and build/release/SHA256SUMS
set -euo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; cd "$R"
B="$R/build/macplayer"
OUT="$R/build/release"
STAGE="$OUT/stage"
APP="$STAGE/Quadrillion Carrots.app"
DMGROOT="$OUT/dmg"
NAME="QuadrillionCarrots-macOS-arm64"
SKIP_DMG=0; [ "${1:-}" = --skip-dmg ] && SKIP_DMG=1
die() { echo "release: $*" >&2; exit 1; }

for f in "$B/UnityPlayer.app/Contents/MacOS/UnityPlayer" \
         "$B/UnityPlayer.app/Contents/Frameworks/GameAssembly.dylib" \
         "$B/UnityPlayer.app/Contents/Frameworks/Startup.dylib" \
         "$B/UnityPlayer.app/Contents/PlugIns/lib_burst_generated.bundle" \
         "$B/UnityPlayer.app/Contents/Resources/Data/globalgamemanagers" \
         "$B/UnityPlayer.app/Contents/Resources/Shaders/libraries.bin" \
         "$B/UnityPlayer.app/Contents/Resources/Shaders/pipelines.bin" \
         "$R/game/GameAssembly.dll" "$R/game/baselib.dll" "$R/native/macplayer/launch.c"; do
  [ -e "$f" ] || die "missing $f (run native/bootstrap.sh or native/macplayer/build.py --urp first)"
done

rm -rf "$STAGE" "$DMGROOT" "$OUT/$NAME.dmg"
mkdir -p "$STAGE" "$DMGROOT"
cp -cR "$B/UnityPlayer.app" "$APP" 2>/dev/null || cp -R "$B/UnityPlayer.app" "$APP"

# The launcher from the current source (standalone layout; user data in Application Support).
clang -O2 -mmacosx-version-min=14.0 "$R/native/macplayer/launch.c" -framework CoreGraphics -o "$APP/Contents/MacOS/Carrots"

# Game data travels inside the bundle. The symlink is relative, so the app can be moved or translocated.
G="$APP/Contents/Resources/Game"
mkdir -p "$G"
rm -f "$G/GameAssembly.dll" "$G/baselib.dll" "$G/Quadrillion_Carrots_Data"
cp -c "$R/game/GameAssembly.dll" "$G/GameAssembly.dll" 2>/dev/null || cp "$R/game/GameAssembly.dll" "$G/GameAssembly.dll"
cp -c "$R/game/baselib.dll" "$G/baselib.dll" 2>/dev/null || cp "$R/game/baselib.dll" "$G/baselib.dll"
ln -s ../Data "$G/Quadrillion_Carrots_Data"
rm -rf "$G/AppData"   # never ship a save
# Windows-only PE plugins (AMD FSR DX12/Vulkan, Windows burst/steam DLLs): the lifted Mac runtime never loads them.
rm -rf "$APP/Contents/Resources/Data/Plugins"
find "$APP" -name .DS_Store -delete 2>/dev/null || true
find "$APP" -name '._*' -delete 2>/dev/null || true
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Every nested Mach-O, then the outer bundle (seals Info.plist and every resource).
for c in "Contents/Frameworks/UnityPlayer.dylib" "Contents/Frameworks/GameAssembly.dylib" \
         "Contents/Frameworks/Startup.dylib" "Contents/PlugIns/lib_burst_generated.bundle" \
         "Contents/MacOS/UnityPlayer" "Contents/MacOS/Carrots"; do
  codesign --force --sign - "$APP/$c" >/dev/null
done
codesign --force --sign - "$APP" >/dev/null
codesign --verify --deep --strict "$APP"

# Every Mach-O must run on macOS 14 (the official UnityPlayer is 12.0).
for c in "Contents/Frameworks/UnityPlayer.dylib" "Contents/Frameworks/GameAssembly.dylib" \
         "Contents/Frameworks/Startup.dylib" "Contents/PlugIns/lib_burst_generated.bundle" \
         "Contents/MacOS/UnityPlayer" "Contents/MacOS/Carrots"; do
  min=$(otool -l "$APP/$c" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')
  case "$min" in
    1[0-4].*|1[0-4]) ;;
    *) die "$c has minos $min (> 14.0): rebuild with -mmacosx-version-min=14.0" ;;
  esac
done

SIZE=$(du -sh "$APP" | cut -f1)
echo "release: signed $APP ($SIZE, macOS 14+ arm64)"
[ "$SKIP_DMG" = 1 ] && exit 0

# DMG: the app, an Applications shortcut, and how to open it on first launch.
cp -cR "$APP" "$DMGROOT/Quadrillion Carrots.app" 2>/dev/null || cp -R "$APP" "$DMGROOT/Quadrillion Carrots.app"
ln -s /Applications "$DMGROOT/Applications"
cat > "$DMGROOT/COMO ABRIR.txt" <<'TXT'
QUADRILLION CARROTS — macOS Apple Silicon (M1 or newer, macOS 14+)

1. Arrastra "Quadrillion Carrots" a la carpeta Applications (si no eres
   administrador, a tu carpeta ~/Applications).
2. Ábrelo desde Applications.
3. La primera vez macOS puede decir que no puede verificar la app (no tenemos
   Developer ID de Apple). Si aparece "No se abrió", pulsa "Finalizar" (no
   "Mover a la papelera"). Ve a Ajustes del Sistema > Privacidad y seguridad >
   Seguridad, pulsa "Abrir de todos modos", confirma "Abrir" y autentica con
   Touch ID o tu contraseña. Solo hace falta una vez (en macOS 15 o posterior,
   clic derecho > Abrir ya no sirve).

Sin Steam, sin cuenta, sin red. La partida y los shaders aprendidos se guardan
en ~/Library/Application Support/QuadrillionCarrots-Mac.

Para evitar el aviso de Gatekeeper, instala con una linea en Terminal:
https://github.com/Caliko06/quadrillion-carrots-recomp#download-and-play

ENGLISH
1. Drag "Quadrillion Carrots" to Applications (if you are not an administrator,
   drag it to your ~/Applications folder instead).
2. Open it from Applications.
3. The first time macOS may say it cannot verify the app (we do not have an
   Apple Developer ID). If macOS says it was not opened, click "Done" (not
   "Move to Trash"). Open System Settings > Privacy & Security > Security,
   click "Open Anyway", confirm "Open", and authenticate with Touch ID or your
   password. Only needed once (on macOS 15+, right-click > Open no longer works).

To skip the Gatekeeper prompt, install with the one-line Terminal command at:
https://github.com/Caliko06/quadrillion-carrots-recomp#download-and-play

No Steam, no account, no network. Saves and learnt shaders live in
~/Library/Application Support/QuadrillionCarrots-Mac.
TXT
hdiutil create -volname "Quadrillion Carrots" -srcfolder "$DMGROOT" -ov \
  -format ULFO -fs HFS+ "$OUT/$NAME.dmg" >/dev/null
(cd "$OUT" && shasum -a 256 "$NAME.dmg" > SHA256SUMS)
echo "release: $OUT/$NAME.dmg ($(du -h "$OUT/$NAME.dmg" | cut -f1))"
cat "$OUT/SHA256SUMS"
