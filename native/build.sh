#!/bin/sh
# Build native/build/daisy/Carrots.app from the Windows game in game/. Needs build/daisy-src (DAISY with
# native/patches applied); native/symbols.sh first for the C library replacements. About an hour from scratch.
# For the Mac player (native/macplayer/build.py): DAISY_OMIT=unityplayer.dll DAISY_SRC_ONLY=1 native/build.sh, a third less code.
# Lifted objects are kept in build/daisy-src/build/app_Carrots/pre and reused by name: delete that folder after
# changing the lifter (build/daisy-src/pe2mac). After changing only the runtime (w64/), native/relink.py is enough.
R="$(cd "$(dirname "$0")/.." && pwd)"; D="${CARROTS_OUT:-$R/native/build/daisy}"; mkdir -p "$D/home" "$D/empty"
V="$R/build/shaders/venv/bin"; [ -x "$V/python" ] && { PATH="$V:$PATH"; export PATH; }
# the measured configuration: imprecise memory faults, weak ordering, -O2, native C library copies
export DAISY_A64_PRECISE="${DAISY_A64_PRECISE:-0}" DAISY_A64_ORDER="${DAISY_A64_ORDER:-fast}" DAISY_A64_OPT="${DAISY_A64_OPT:--O2}"
[ -f "$R/build/symbols/crt.txt" ] && export DAISY_A64_CRT="${DAISY_A64_CRT:-$R/build/symbols/crt.txt}"
cd "$R/build/daisy-src" && HOME="$D/home" DAISY_OUT="$D" DAISY_SYS="$D/empty" DAISY_DATA="$D/empty" LIFT_PROCS="${LIFT_PROCS:-8}" \
  python3 -I -B tools/daisy64.py "$R/game" Quadrillion_Carrots.exe Carrots --arch arm64 --plugins --skip d3d12core.dll,dstoragecore.dll,fsr4unityplugin.dll,amd_fidelityfx_upscaler_dx12.dll,amd_fidelityfx_upscaler_vk.dll,handheldhelper.dll \
  > "$D/convert.log" 2>&1
rc=$?; echo "rc=$rc" >> "$D/convert.log"; [ "$rc" = 0 ] || exit "$rc"
[ -z "${DAISY_SRC_ONLY:-}" ] || exit 0   # sources and objects only, which is all native/macplayer/build.py needs
# the app step carries on when its copy fails (a full disk leaves a truncated binary): put a clone of the linked one in
exe="$D/Carrots.app/Contents/MacOS/Carrots"; rm -f "$exe" && cp -c "$D/bin" "$exe" && rm -f "$D/bin" || exit 1
# Direct3D 11 shaders are rewritten to Metal the first time the game binds them (W64_LEARN_DIR keeps them).
H="$D/Carrots.app/Contents/Helpers"; mkdir -p "$H"
printf '#!/bin/sh\nexec /opt/homebrew/bin/python3 -I -B "%s/build/daisy-src/tools/dxone.py" "$@"\n' "$R" > "$H/dxshader"; chmod 755 "$H/dxshader"
codesign -s - -f "$H/dxshader"; codesign -s - -f "$D/Carrots.app"
