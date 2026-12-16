#!/bin/bash
# Build the isolated runtime in build/fex: pinned Wine+FEX, pinned DXMT, shim, prefix (Retina, CoreAudio).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="${FEX_BUILD:-$ROOT/build/fex}"
[ -e "$B/runtime/install" -o -e "$B/prefix" ] && { echo "$B already has a runtime or prefix; remove it first" >&2; exit 1; }
mkdir -p "$B/dl" "$B/runtime" "$B/dxmt" "$B/dylibs"
get() { # url sha256 dest
  curl -fsSL -o "$3" "$1"
  echo "$2  $3" | shasum -a 256 -c -
}
get https://github.com/Irz-Z/wine-macos-native/releases/download/v0.1.0/wine-macos-native-arm64-v0.1.0.tar.gz \
    355d5fc366c35c71b5a3e1ed95f6d208fd1f13ac12ae03ad5880a9186c63c5cb "$B/dl/wine.tgz"
get https://github.com/3Shain/dxmt/releases/download/v0.81/dxmt-v0.81.tar.gz \
    476e59eccd974c3dc74510ea8a9d8d923684414ff1a67c3c76d919cc05eccbe3 "$B/dl/dxmt.tgz"
tar -xzf "$B/dl/wine.tgz" -C "$B/runtime"
tar -xzf "$B/dl/dxmt.tgz" -C "$B/dxmt"
W="$B/runtime/install/lib/wine"
D="$(dirname "$(find "$B/dxmt" -type d -name aarch64-unix | head -1)")"
cp "$D"/aarch64-windows/{d3d11,dxgi,d3d10core,winemetal}.dll "$W/aarch64-windows/"
cp "$D/aarch64-unix/winemetal.so" "$W/aarch64-unix/"
clang -arch arm64 -dynamiclib -Wno-deprecated-declarations -o "$B/dxmt/shim.dylib" \
  "$ROOT/armhost/dxmt_shim.m" -framework Cocoa -framework Metal -framework QuartzCore -framework AudioToolbox
ln -sf /opt/homebrew/lib/libfreetype.6.dylib "$B/dylibs/"   # optional: Wine dialog fonts
python3 "$ROOT/armhost/patch_ntdll.py" "$B"   # x64 syscall stubs read an unmapped KUSER_SHARED_DATA
python3 "$ROOT/armhost/game_mode.py" "$B"     # macOS Game Mode while fullscreen
run() { FEX_BUILD="$B" "$ROOT/armhost/run.sh" --wine "$@"; }
run wineboot -i
run reg add 'HKLM\Software\Microsoft\Wow64\amd64' /ve /d libarm64ecfex.dll /f
# 1:1 pixels on HiDPI displays (Wine only applies it when the display mode is 2x). Without it the
# game renders at half resolution and the Metal layer doubles it with nearest filtering.
run reg add 'HKCU\Software\Wine\Mac Driver' /v RetinaMode /d y /f
run reg add 'HKCU\Control Panel\Desktop' /v LogPixels /t REG_DWORD /d 192 /f
cp "$D"/aarch64-windows/{d3d11,dxgi,d3d10core,winemetal}.dll "$B/prefix/drive_c/windows/system32/"
FEX_BUILD="$B" "$ROOT/armhost/run.sh" --kill || true
rm "$B/dl/wine.tgz" "$B/dl/dxmt.tgz"
echo "ready: armhost/run.sh"
