#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
HERE="$PWD/packaging"
STAGE="$PWD/Quadrillion Carrots.app"
GAME_EXE="$PWD/game/Quadrillion_Carrots.exe"
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
mkdir -p "$STAGE/Contents/"{MacOS,Resources}
cp "$HERE/Info.plist.template" "$STAGE/Contents/Info.plist"
clang -arch arm64 -framework Foundation "$HERE/main.m" -o "$STAGE/Contents/MacOS/QuadrillionCarrots"
python3 "$HERE/extract_icon.py" "$GAME_EXE" "$ICON_TMP/game.ico" >/dev/null
sips -s format png "$ICON_TMP/game.ico" --out "$ICON_TMP/base.png" >/dev/null
mkdir -p "$ICON_TMP/QuadrillionCarrots.iconset"
for spec in "16 icon_16x16" "32 icon_16x16@2x" "32 icon_32x32" "64 icon_32x32@2x" \
            "128 icon_128x128" "256 icon_128x128@2x" "256 icon_256x256" "512 icon_256x256@2x" \
            "512 icon_512x512" "1024 icon_512x512@2x"; do
  set -- $spec
  sips -z "$1" "$1" "$ICON_TMP/base.png" --out "$ICON_TMP/QuadrillionCarrots.iconset/$2.png" >/dev/null
done
iconutil -c icns "$ICON_TMP/QuadrillionCarrots.iconset" -o "$STAGE/Contents/Resources/QuadrillionCarrots.icns"
codesign --force --sign - "$STAGE"
codesign --verify --strict "$STAGE"
