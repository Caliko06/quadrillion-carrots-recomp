#!/bin/bash
set -eu
# The owner works on the Mac mini: tests never open the game there. They run on the Air (native/air.sh).
if [ "$(sysctl -n hw.model)" = Mac16,10 ] && [ -z "${OWNER_ASKED:-}" ]; then echo "no se prueba en la Mini; usa native/air.sh" >&2; exit 9; fi
cd "$(dirname "$0")/../../build/macplayer"
# one game at a time on this machine (GPU, Steam): wait for the turn
lock=../testruns/.lock
mkdir -p ../testruns
busy(){ pgrep -x UnityPlayer >/dev/null || pgrep -f '^[^ ]*/Carrots\.app/Contents/MacOS/Carrots|^[^ ]*Quadrillion_Carrots\.exe' >/dev/null; }
until ! busy && mkdir "$lock" 2>/dev/null; do sleep 2; done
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
# the app's own launcher (launch.c) with the tests' folders; sound is mixed and measured but never reaches the speakers
export DAISY_STEAMCLIENT="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib"
export HOME="$PWD/home" CFFIXED_USER_HOME="$PWD/home" W64_ROOT="$PWD/data" W64_MUTE=1 MAC_LOG="$PWD/player.log"
ulimit -c 0
./UnityPlayer.app/Contents/MacOS/Carrots ${MAC_WIDTH:+-screen-fullscreen "${MAC_FULL:-1}" -screen-width "$MAC_WIDTH" -screen-height "$MAC_HEIGHT"} "$@" >run.log 2>&1 &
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
            state=menu; pressed=$i
        elif [ "$state" = menu ] && ((i-pressed>=10)) && ! grep -q 'loaded=.* 3' player.log; then
            ./ginput "$pid" key 36 80; pressed=$i   # the window was not in front yet
        elif [ "$state" = menu ] && grep -q 'loaded=.* 3' player.log &&
            grep -q "Field .*generates" player.log; then
            sleep 4
            capture farm
            if [ -n "${MAC_GLASS:-}" ]; then   # what reaches the display (native/tools/glass.swift), seconds per mode
                for m in still pan latency; do ../tools/glass "$pid" "glass-$m.tsv" "$m" "$MAC_GLASS" | tee "glass-$m.txt"; done
                for _ in 1 2 3; do ioreg -r -d 1 -w 0 -c IOAccelerator | grep -o '"Device Utilization %"=[0-9]*'; sleep 1; done
                footprint "$pid" | sed -n 2p; grep 'sound t=' player.log run.log | tail -3; capture end
            fi
            if [ -n "${MAC_WALK:-}" ]; then   # seconds of walking through the plants while turning
                end=$((SECONDS+MAC_WALK))
                while [ $SECONDS -lt $end ]; do ./ginput "$pid" key 13 5000; ./ginput "$pid" key 49 100; ./ginput "$pid" key 2 1500; done >/dev/null 2>&1 &
                ../tools/glass "$pid" glass-walk.tsv pan "$MAC_WALK" | tee glass-walk.txt; wait $! || true; capture walk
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
