#!/bin/bash
# Isolated, muted, bounded game run for measurements and screenshots.
# Runs an APFS clone of the play prefix, so the real save is never written. The game needs Steam to start:
# it goes through build/steam-ro, where every account write (stats, achievements, cloud) is a no-op.
#
#   armhost/testrun.sh <label> [seconds-after-window] [input-script]
#
# env  CARROTS_BUILD   runtime + prefix to test         (default build/fex)
#      CARROTS_GAME    game directory                   (default game/)
#      CARROTS_RUNTIME Wine runtime to run              (default $CARROTS_BUILD/runtime/install)
#      CARROTS_PREFIX  prefix to clone                  (default $CARROTS_BUILD/prefix)
#      CARROTS_SHIM    dylib(s) to inject, ':' list     (default $CARROTS_BUILD/dxmt/shim.dylib)
#      CARROTS_SAVE    dir holding Game/ and Platform/  (default: the play save)
#      CARROTS_PERF=0  no frame instrumentation
#      CARROTS_KEEP=1  keep the cloned prefix afterwards
# Everything else in the environment (DXMT_CONFIG, ...) reaches the game.
#
# input script lines: "<seconds-after-window> <command>", command one of
#   shot <name> | ram <name> | key <code> [hold_ms] | click <x%> <y%> | move <dx> <dy> | drag <dx> <dy> <steps>
#
# output build/testruns/<label>/: summary.txt perf.log ram-*.txt shot-*.png Player.log run.log
# Only one run at a time (lock). Refuses to start while anyone is playing.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="$1"; SECS="${2:-60}"; SCRIPT="${3:-/dev/null}"
case "$LABEL" in ""|*/*|*..*|.*) echo "bad label"; exit 1 ;; esac
[ "$SCRIPT" = /dev/null ] || SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
B="${CARROTS_BUILD:-$ROOT/build/fex}"
GAME="${CARROTS_GAME:-$ROOT/game}"
SHIM="${CARROTS_SHIM:-$B/dxmt/shim.dylib}"
R="${CARROTS_RUNTIME:-$B/runtime/install}"
RUN="$ROOT/build/testruns/$LABEL"
T="$ROOT/build/tools"
mkdir -p "$T" "$ROOT/build/testruns"

LOCK="$ROOT/build/testruns/.lock"
for i in $(seq 240); do
  mkdir "$LOCK" 2>/dev/null && break
  [ "$i" = 240 ] && { echo "lock busy: $(cat "$LOCK/owner" 2>/dev/null)"; exit 2; }
  sleep 5
done
echo "$LABEL pid=$$" > "$LOCK/owner"
trap 'rm -rf "$LOCK"' EXIT
# Wine processes show as "Z:\\...\\game.exe" or ".../bin/wine ...": a shell that only mentions the name is not a game.
if pgrep -f '^([A-Za-z]:\\|[^ ]*/wine[0-9]* ).*Quadrillion_Carrots\.exe' >/dev/null; then
  echo "a game is already running (someone may be playing): not measuring over it"; exit 3
fi
for s in findwin ginput uptime; do
  [ "$T/$s" -nt "$ROOT/armhost/tools/$s.swift" ] || swiftc -O -o "$T/$s" "$ROOT/armhost/tools/$s.swift"
done
"$ROOT/armhost/tools/steam_readonly.sh" >/dev/null
[ "$T/perf.dylib" -nt "$ROOT/armhost/tools/perf.m" ] || clang -arch arm64 -dynamiclib -O2 -fno-objc-arc \
  -framework Metal -framework QuartzCore -framework Foundation -o "$T/perf.dylib" "$ROOT/armhost/tools/perf.m"

rm -rf "$RUN"; mkdir -p "$RUN"
cp -cR "${CARROTS_PREFIX:-$B/prefix}" "$RUN/prefix"
SAVE="$(ls -d "$RUN"/prefix/drive_c/users/*/AppData/LocalLow/"OWN IT SOLUTIONS/Quadrillion Carrots")"
if [ -n "${CARROTS_SAVE:-}" ]; then
  rm -rf "$SAVE/Game" "$SAVE/Platform" "$SAVE.recovery"
  cp -R "$CARROTS_SAVE/Game" "$CARROTS_SAVE/Platform" "$SAVE/"
fi
W=(env WINEPREFIX="$RUN/prefix" WINEARM64ECEMU=1 WINEDEBUG="${WINEDEBUG:--all,err+all}"
   DYLD_FALLBACK_LIBRARY_PATH="$B/dylibs:/opt/homebrew/lib:/usr/lib" CARROTS_MUTE=1 DXMT_LOG_PATH="$RUN"
   WINEDLLOVERRIDES="winedbg.exe=d" SteamAppId=5152560 SteamGameId=5152560 CARROTS_STEAM_READONLY=1
   STEAM_COMPAT_CLIENT_INSTALL_PATH="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS"
   WINEDLLPATH="$ROOT/build/steam-ro/wine")
pgrep -x steam_osx >/dev/null || { echo "Steam is not running: the game cannot start"; exit 5; }
cleanup() {
  "${W[@]}" "$R/bin/wineserver" -k 2>/dev/null || true
  "${W[@]}" "$R/bin/wineserver" -w 2>/dev/null || true
  [ "${CARROTS_KEEP:-0}" = 1 ] || rm -rf "$RUN/prefix"
  rm -rf "$LOCK"
}
trap cleanup EXIT

START=$(date +%s)
pgrep -f 'wine|\.exe' > "$RUN/before.pids" || true
[ "${CARROTS_PERF:-1}" = 1 ] && SHIM="$SHIM:$T/perf.dylib"
( cd "$GAME" && exec "${W[@]}" DYLD_INSERT_LIBRARIES="$SHIM" CARROTS_PERF="$RUN/perf.log" \
    "$R/bin/wine" "$ROOT/build/steam-ro/steamhost.exe" -- "Z:$GAME/Quadrillion_Carrots.exe" -logFile "Z:$RUN/Player.log" -force-d3d11 ) > "$RUN/run.log" 2>&1 &

WIN=""
for i in $(seq 180); do WIN="$("$T/findwin")" && break; sleep 1; done
[ -n "$WIN" ] || { echo "no game window after 180 s"; tail -5 "$RUN/run.log"; exit 4; }
T0=$(date +%s)
UP0=$("$T/uptime")
echo "window after $((T0 - START)) s: $WIN" | tee "$RUN/window.txt"
# Wine rewrites process titles and hides env from ps: the run's processes are the Wine ones new since launch.
pids() { pgrep -f 'wine|\.exe' | grep -vxF -f "$RUN/before.pids" | tr '\n' ' '; }
ram() { local p; p="$(pids)"; [ -n "$p" ] && footprint $p > "$RUN/ram-$1.txt" 2>&1 || true; }
until_t() { while [ $(( $(date +%s) - T0 )) -lt "$1" ]; do sleep 0.2; done; }

while read -r -u3 at cmd a1 a2 a3; do
  case "$at" in ""|\#*) continue ;; esac
  until_t "$at"
  read -r PID WID WW WH WX WY <<<"$("$T/findwin")" || { echo "window gone at $at s"; break; }
  case "$cmd" in
    shot)  screencapture -x -o -l "$WID" "$RUN/shot-$a1.png" || true ;;
    ram)   ram "$a1" ;;
    key)   "$T/ginput" "$PID" key "$a1" "${a2:-60}" ;;
    click) "$T/ginput" "$PID" click $((WX + a1 * WW / 100)) $((WY + a2 * WH / 100)) ;;
    move)  "$T/ginput" "$PID" move $((WX + WW / 2)) $((WY + WH / 2)) "$a1" "$a2" ;;
    drag)  "$T/ginput" "$PID" drag $((WX + WW / 2)) $((WY + WH / 2)) "$a1" "$a2" "$a3" ;;
    *)     echo "unknown command: $cmd" ;;
  esac
done 3< "$SCRIPT"
until_t "$SECS"
ram end
sleep 1
python3 -I "$ROOT/armhost/tools/perf_summary.py" "$RUN" "$UP0" | tee "$RUN/summary.txt"
