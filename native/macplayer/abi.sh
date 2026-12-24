#!/bin/bash
# list what the bridge has to convert (see abi.py); no window, no game
R="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$R/build/macplayer" || exit 1
PY=python3; [ -x "$R/build/shaders/venv/bin/python" ] && PY="$R/build/shaders/venv/bin/python"
W64_ROOT=$PWD/data W64_EAGER=1 W64_MUTE=1 W64_NOALERT=1 exec "$PY" -u ../../native/macplayer/${1:-abi.py}
