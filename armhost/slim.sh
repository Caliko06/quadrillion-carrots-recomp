#!/bin/bash
# Slim program files in build/slim, built from build/fex/runtime, build/steam and game/.
# No DLL the game could load is removed: every 64-bit Wine PE stays, only its debug symbols are stripped.
# What goes is what a 64-bit D3D11 game cannot use: 32-bit PEs, headers, import libraries, Wine's build
# tools, the D3D12 runtime and Unity's crash watcher (a second process).
#
#   armhost/slim.sh                    build build/slim/{runtime,steam,game}
#   armhost/slim.sh dedupe <prefix>    make the prefix's copies of runtime DLLs share blocks with the slim ones
#
# The prefix (and the save in it) is user data: dedupe only replaces files that are byte-identical to the
# full runtime's, with a stripped clone of the same file. steam/run.sh uses build/slim when it exists.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/build/fex/runtime/install"
O="$ROOT/build/slim"
STRIP="${LLVM_STRIP:-/opt/homebrew/opt/llvm/bin/llvm-strip}"
if pgrep -f '^([A-Za-z]:\\|[^ ]*/wine[0-9]* ).*Quadrillion_Carrots\.exe' >/dev/null; then
  echo "close the game first"; exit 3
fi

if [ "${1:-}" = dedupe ]; then
  python3 -I - "$R/lib/wine/aarch64-windows" "$O/runtime/lib/wine/aarch64-windows" "$2/drive_c" <<'PY'
import filecmp, os, subprocess, sys
full, slim, drive = sys.argv[1:]
names = {f.lower(): f for f in os.listdir(full)}
count = size = 0
for dp, _, files in os.walk(drive, followlinks=False):  # the prefix links to ~/Documents and friends
    for f in files:
        path, src = os.path.join(dp, f), names.get(f.lower())
        if not src or os.path.islink(path):
            continue
        was, now = os.path.join(full, src), os.path.join(slim, src)
        if not (os.path.isfile(now) and filecmp.cmp(path, was, shallow=False)):
            continue
        size += os.path.getsize(path)
        subprocess.run(["cp", "-cp", now, path + ".slim"], check=True)
        os.replace(path + ".slim", path)
        count += 1
print(f"dedupe: {count} files now share blocks with the slim runtime (were {size / 1e6:.0f} MB of copies)")
PY
  exit 0
fi

[ -x "$STRIP" ] || { echo "llvm-strip not found: brew install llvm"; exit 1; }
rm -rf "$O/runtime" "$O/steam" "$O/game"   # program files only, never a prefix
mkdir -p "$O/steam/wine/aarch64-unix"

cp -cRp "$R" "$O/runtime"
rm -rf "$O/runtime/lib/wine/i386-windows" "$O/runtime/include"
find "$O/runtime" -type f \( -name '*.a' -o -name '*.orig' \) -delete
find "$O/runtime/bin" -type f ! -name wine ! -name wineserver -delete
cp -cp "$ROOT/build/steam/steamhost.exe" "$ROOT/build/steam/steamclient64.dll" "$O/steam/"
cp -cp "$ROOT/build/steam/wine/aarch64-unix/lsteamclient.so" "$O/steam/wine/aarch64-unix/"
# Strip DWARF and COFF symbols from the Windows PEs; a file llvm-strip cannot read stays as it was.
find "$O/runtime/lib/wine/aarch64-windows" "$O/steam" -type f \( -name '*.dll' -o -name '*.exe' -o -name '*.drv' \
  -o -name '*.sys' -o -name '*.ocx' -o -name '*.cpl' -o -name '*.acm' -o -name '*.ax' \) -print0 |
  STRIP="$STRIP" xargs -0 -P 10 -I{} sh -c '"$STRIP" --strip-all -o "$1.s" "$1" 2>/dev/null && mv -f "$1.s" "$1" || rm -f "$1.s"' _ {}

cp -cRp "$ROOT/game" "$O/game"
rm -f "$O/game/D3D12/D3D12Core.dll" "$O/game/UnityCrashHandler64.exe"
du -sh "$O/runtime" "$O/steam" "$O/game"
