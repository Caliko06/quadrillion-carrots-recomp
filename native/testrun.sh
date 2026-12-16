#!/bin/bash
# Muted (W64_MUTE=1), bounded run of the native ARM64 build (native/build/daisy), for measurements and screenshots.
# The save is copied into the app's own data folder; Steam account writes are no-ops.
#   native/testrun.sh <label> [seconds-after-window] [input-script]     (input script: see armhost/testrun.sh,
#   plus: sample <name> <secs> | gpu <name> | cpu <name> | glass <name> still|pan|latency <secs>)
# env CARROTS_SAVE  dir holding Game/ and Platform/ (default build/save-backup); CARROTS_ARGS comma-separated player args
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="$1"; SECS="${2:-60}"; SCRIPT="${3:-/dev/null}"
case "$LABEL" in ""|*/*|*..*|.*) echo "bad label"; exit 1 ;; esac
[ "$SCRIPT" = /dev/null ] || SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
B="${CARROTS_BUILD:-$ROOT/native/build/daisy}"; APP="$B/Carrots.app/Contents/MacOS/Carrots"; RUN="$ROOT/build/testruns/native-$LABEL"; T="$ROOT/build/tools"
[ -x "$APP" ] || { echo "no native app: build it first"; exit 1; }
mkdir -p "$T" "$ROOT/build/testruns"
LOCK="$ROOT/build/testruns/.lock"
mkdir "$LOCK" 2>/dev/null || { echo "lock busy: $(cat "$LOCK/owner" 2>/dev/null)"; exit 2; }
echo "native-$LABEL pid=$$" > "$LOCK/owner"; trap 'rm -rf "$LOCK"' EXIT
pgrep -f '^([A-Za-z]:\\|[^ ]*/wine[0-9]* ).*Quadrillion_Carrots\.exe|Carrots\.app/Contents/MacOS/Carrots' >/dev/null && { echo "a game is already running"; exit 3; }
pgrep -x steam_osx >/dev/null || { echo "Steam is not running: the game cannot start"; exit 5; }
for s in findwin ginput uptime; do [ "$T/$s" -nt "$ROOT/armhost/tools/$s.swift" ] || swiftc -O -o "$T/$s" "$ROOT/armhost/tools/$s.swift"; done
[ "$T/glass" -nt "$ROOT/native/tools/glass.swift" ] || swiftc -O -o "$T/glass" "$ROOT/native/tools/glass.swift"
[ "$T/perf.dylib" -nt "$ROOT/armhost/tools/perf.m" ] || clang -arch arm64 -dynamiclib -O2 -fno-objc-arc -framework Metal -framework QuartzCore -framework Foundation -o "$T/perf.dylib" "$ROOT/armhost/tools/perf.m"
rm -rf "$RUN"; mkdir -p "$RUN" "$B/learn"
SAVE="$B/data/AppData/OWN IT SOLUTIONS/Quadrillion Carrots"; S="${CARROTS_SAVE:-$ROOT/build/save-backup}"
rm -rf "$SAVE/Game" "$SAVE/Platform"; mkdir -p "$SAVE"; cp -R "$S/Game" "$S/Platform" "$SAVE/"
rm -f "$B/data/Player.log"
env W64_MUTE=1 W64_ROOT="$B/data" W64_LEARN_DIR="$B/learn" W64_NOALERT=1 W64_MISSING=1 SteamAppId=5152560 SteamGameId=5152560 \
  CARROTS_STEAM_READONLY=1 W64_ARGS="${CARROTS_ARGS:--force-d3d11},-logFile,C:\\daisy\\Player.log" \
  CARROTS_PERF="$RUN/perf.log" DYLD_INSERT_LIBRARIES="$T/perf.dylib" "$APP" > "$RUN/run.log" 2>&1 &
PID=$!
cleanup() { kill "$PID" 2>/dev/null || true; sleep 1; kill -9 "$PID" 2>/dev/null || true; cp "$B/data/Player.log" "$RUN/" 2>/dev/null || true; rm -rf "$LOCK"; }
trap cleanup EXIT
START=$(date +%s); WIN=""
for i in $(seq "${CARROTS_WINDOW_WAIT:-240}"); do   # a fatal message box means no game window will come
  kill -0 "$PID" 2>/dev/null || break; WIN="$("$T/findwin")" && break
  grep -qs 'w64: MessageBox' "$RUN/run.log" "$B/data/Player.log" && break; sleep 1
done
[ -n "$WIN" ] || { echo "no game window"; "$T/findwin" --all | tee "$RUN/windows.txt"
  while read -r _ wid ww wh _; do [ "$ww" -gt 100 ] && screencapture -x -o -l "$wid" "$RUN/nowin-$wid.png" || true; done < "$RUN/windows.txt"
  grep -hs 'w64: MessageBox\|^steam:' "$RUN/run.log" "$B/data/Player.log" | tail -8; tail -5 "$RUN/run.log"; exit 4; }
T0=$(date +%s); UP0=$("$T/uptime"); echo "window after $((T0 - START)) s: $WIN" | tee "$RUN/window.txt"
until_t() { while [ $(( $(date +%s) - T0 )) -lt "$1" ]; do kill -0 "$PID" 2>/dev/null || return 1; sleep 0.2; done; }
while read -r -u3 at cmd a1 a2 a3; do
  case "$at" in ""|\#*) continue ;; esac
  until_t "$at" || { echo "game exited before $at s"; break; }
  read -r GPID WID WW WH WX WY <<<"$("$T/findwin")" || { echo "window gone at $at s"; break; }
  case "$cmd" in
    shot)  screencapture -x -o -l "$WID" "$RUN/shot-$a1.png" || true ;;
    ram)   footprint "$PID" > "$RUN/ram-$a1.txt" 2>&1 || true ;;
    sample) sample "$PID" "${a2:-5}" -file "$RUN/sample-$a1.txt" >/dev/null 2>&1 || true ;;
    gpu)   for _ in 1 2 3 4 5; do ioreg -r -d 1 -w 0 -c IOAccelerator | grep -o '"[A-Za-z]* Utilization %"=[0-9]*' | tr '\n' ' '; echo; sleep 1; done > "$RUN/gpu-$a1.txt" ;;
    cpu)   ps -M "$PID" > "$RUN/cpu-$a1.txt" 2>&1 || true ;;
    key)   "$T/ginput" "$GPID" key "$a1" "${a2:-60}" ;;
    click) "$T/ginput" "$GPID" click $((WX + a1 * WW / 100)) $((WY + a2 * WH / 100)) ;;
    move)  "$T/ginput" "$GPID" move $((WX + WW / 2)) $((WY + WH / 2)) "$a1" "$a2" ;;
    drag)  "$T/ginput" "$GPID" drag $((WX + WW / 2)) $((WY + WH / 2)) "$a1" "$a2" "$a3" ;;
    glass) "$T/glass" "$GPID" "$RUN/glass-$a1.tsv" "$a2" "${a3:-10}" | tee "$RUN/glass-$a1.txt" ;;   # what reaches the display
    *)     echo "unknown command: $cmd" ;;
  esac
done 3< "$SCRIPT"
until_t "$SECS" || true
kill -0 "$PID" 2>/dev/null && { footprint "$PID" > "$RUN/ram-end.txt" 2>&1 || true; }
python3 -I "$ROOT/armhost/tools/perf_summary.py" "$RUN" "$UP0" | tee "$RUN/summary.txt"
