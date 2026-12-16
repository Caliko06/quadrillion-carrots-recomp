#!/bin/bash
set -eu
cd "$(dirname "$0")/../../build/macplayer"
if pgrep -x UnityPlayer >/dev/null || pgrep -f '^([^ ]*/)?UnityPlayer\.app/Contents/MacOS/UnityPlayer|^[^ ]*/Carrots\.app/Contents/MacOS/Carrots|^[^ ]*Quadrillion_Carrots\.exe' >/dev/null; then echo "jugador activo"; exit 1; fi
lock=../testruns/.lock
mkdir -p ../testruns
mkdir "$lock" || exit 2
echo "macplayer pid=$$" > "$lock/owner"
# kill -9 during SteamAPI_Init can wedge the Steam client (no game starts until Steam restarts): TERM first, then wait
stop(){ kill "$1" 2>/dev/null || return 0; for _ in 1 2 3 4 5; do kill -0 "$1" 2>/dev/null || return 0; sleep 1; done; kill -9 "$1" 2>/dev/null || true; }
cleanup(){
    if [ -n "${pid:-}" ]; then stop "$pid"; fi
    rm "$lock/owner"
    rmdir "$lock"
}
trap cleanup EXIT
mkdir -p home/Library/Logs
if [ "${MAC_FARM:-0}" = 1 ]; then
    for tool in window ginput; do
        src="../../native/macplayer/window.swift"
        if [ "$tool" = ginput ]; then src="../../armhost/tools/ginput.swift"; fi
        [ "$tool" -nt "$src" ] || swiftc -O -o "$tool" "$src"
    done
fi
: >player.log
export DAISY_STEAMCLIENT="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib"
export HOME="$PWD/home" CFFIXED_USER_HOME="$PWD/home" W64_ROOT="$PWD/data" W64_NOALERT=1 W64_MUTE=1 W64_EAGER=1 SteamAppId=5152560 SteamGameId=5152560 CARROTS_STEAM_READONLY=1
ulimit -c 0
DYLD_INSERT_LIBRARIES="$PWD/mute.dylib" ./UnityPlayer.app/Contents/MacOS/UnityPlayer -logFile "$PWD/player.log" -force-metal -noaudio -disable-crash-handler -screen-fullscreen 0 -screen-width "${MAC_WIDTH:-960}" -screen-height "${MAC_HEIGHT:-540}" "$@" >run.log 2>&1 &
pid=$!
echo "$pid" >pid

capture(){
    local window
    window=$(./window "$pid") || return 1
    screencapture -x -o -l "$window" "$1.png"
}
state=start
for ((i=0;i<${SECONDS_LIMIT:-32};i++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
    if [ "${MAC_FARM:-0}" = 1 ]; then
        if [ "$state" = start ] && grep -q 'Initialization completed successfully' player.log &&
            grep -q 'loaded=.* 2' player.log; then
            capture menu
            echo "Enter pid=$pid t=$i"
            ./ginput "$pid" key 36 80
            state=menu
        elif [ "$state" = menu ] && grep -q 'loaded=.* 3' player.log &&
            grep -q "Field .*generates" player.log; then
            sleep 4
            capture farm
            if [ -n "${MAC_GLASS:-}" ]; then   # what reaches the display (native/tools/glass.swift), seconds per mode
                for m in still pan latency; do ../tools/glass "$pid" "glass-$m.tsv" "$m" "$MAC_GLASS" | tee "glass-$m.txt"; done
                for _ in 1 2 3; do ioreg -r -d 1 -w 0 -c IOAccelerator | grep -o '"Device Utilization %"=[0-9]*'; sleep 1; done
                footprint "$pid" | sed -n 2p; capture end
            fi
            state=farm
            break
        fi
    fi
done
stop "$pid"
wait "$pid" || true
pid=
grep '^macplayer: frame=' player.log | tail -20 || true
if [ "${MAC_FARM:-0}" = 1 ] && [ "$state" != farm ]; then exit 3; fi
