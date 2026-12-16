#!/bin/bash
# list what the bridge has to convert (see abi.py); no window, no game
cd "$(dirname "$0")/../../build/macplayer" && W64_ROOT=$PWD/data W64_EAGER=1 W64_MUTE=1 W64_NOALERT=1 CARROTS_STEAM_READONLY=1 exec python3 -u ../../native/macplayer/${1:-abi.py}
