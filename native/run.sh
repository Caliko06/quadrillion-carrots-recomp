#!/bin/sh
# Launch the ARM64 build (audio is hard-muted in the runtime). Logs: build/run.log, frame dump: build/shot.bgra
D="$(cd "$(dirname "$0")" && pwd)/build"; B="$D/daisy"
export HOME="$D/home"; mkdir -p "$HOME/Library/Logs"
export W64_ROOT="$B/data" W64_LEARN_DIR="$B/learn" W64_MISSING=1 W64_NOALERT=1 W64_SHOT="$D/shot" W64_SHOT_AT=30
export W64_ARGS="-force-d3d11,-screen-fullscreen,0,-screen-width,960,-screen-height,540"
exec "$B/Carrots.app/Contents/MacOS/Carrots" > "$D/run.log" 2>&1
