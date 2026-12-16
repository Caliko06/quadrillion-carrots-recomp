#!/bin/bash
# Run the Mac player on the MacBook Air (ssh air), in the background graphics session of its user: nothing shows on any screen.
#   [LAB=build/lab/<name>] native/air.sh [--nosync] <label> [NAME=value ...]     result in build/testruns/air/<label>/
# Needs Steam open on the Air (ssh air open -g -j /Applications/Steam.app).
# SCRIPT=<name> picks what is played (native/tools/scripts, drive.m draws off screen and takes the pictures).
# SECONDS_LIMIT (60), MEMORY_LIMIT_MB (10000: the game is stopped above it). Sound muted, Steam read-only.
set -eu
cd "$(dirname "$0")/.."
dest=RE-CARROTS${LAB:+/build/lab/$(basename "$LAB")}   # LAB=build/lab/<name>: that engineer's own copy, also on the Air
ssh air "mkdir -p $dest/build"
if [ "${1:-}" = --nosync ]; then shift; else
  rsync -a --delete --exclude unity.asm --exclude /obj --exclude /src --exclude /home --exclude /air --exclude '*.png' --exclude '*.tsv' --exclude 'player.log' "${LAB:-.}/build/macplayer" "air:$dest/build/"
  rsync -a --exclude /native/build --exclude node_modules "${LAB:-.}/native" armhost "air:$dest/"; fi
label=$1; shift; out=build/testruns/air/${LAB:+$(basename "$LAB")-}$label; mkdir -p "$out"
ssh air 'bash -s' -- "$dest" "$label" "$@" <<'R'
set -u
dest=$1; label=$2; shift 2; cd ~/"$dest/build/macplayer" || exit 1
until mkdir ~/RE-CARROTS/.turn 2>/dev/null; do p=$(cat ~/RE-CARROTS/.turn/pid 2>/dev/null); [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null && rm -rf ~/RE-CARROTS/.turn; sleep 2; done   # 16 GB: one game at a time
echo $$ > ~/RE-CARROTS/.turn/pid; trap 'rm -rf ~/RE-CARROTS/.turn' EXIT
 R=$PWD; O=$R/air/$label; rm -rf "$R/air/${label:?}"; mkdir -p "$O" home/Library/Logs
for v in "$@"; do export "$v"; done
ln -sfn "$R/UnityPlayer.app/Contents/Resources/Data" data/Quadrillion_Carrots_Data
env_xml=""; for v in UNITY_USE_METAL_DISPLAY_LINK=0 MAC_INSERT="$R/drive.dylib" DRIVE="$HOME/$dest/native/tools/scripts/${SCRIPT:-farm}.txt" DRIVE_OUT="$O" HOME="$R/home" CFFIXED_USER_HOME="$R/home" W64_ROOT="$R/data" W64_MUTE=1 MAC_LOG="$O/player.log" DAISY_STEAMCLIENT="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib" "$@"; do
  env_xml+="<key>${v%%=*}</key><string>${v#*=}</string>"; done
cat > "$O/job.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>carrots.test</string><key>RunAtLoad</key><true/>
<key>ProgramArguments</key><array><string>$R/UnityPlayer.app/Contents/MacOS/Carrots</string><string>-screen-fullscreen</string><string>0</string><string>-screen-width</string><string>${MAC_WIDTH:-1920}</string><string>-screen-height</string><string>${MAC_HEIGHT:-1080}</string></array>
<key>WorkingDirectory</key><string>$R</string><key>StandardOutPath</key><string>$O/run.log</string><key>StandardErrorPath</key><string>$O/run.log</string><key>EnvironmentVariables</key><dict>$env_xml</dict></dict></plist>
P
launchctl bootout gui/$(id -u)/carrots.test 2>/dev/null; launchctl bootstrap gui/$(id -u) "$O/job.plist" || exit 2
for ((i=1;i<=${SECONDS_LIMIT:-60};i++)); do
  sleep 1; pid=$(pgrep -x UnityPlayer) || { [ $i -gt 5 ] && { echo "ended at ${i}s"; break; }; continue; }
  if ((i%3==0)); then mb=$(footprint "$pid" 2>/dev/null | sed -n 's/.*Footprint: \([0-9]*\) \(.B\).*/\1 \2/p'); echo "$i $mb" >> "$O/memory.txt"
    set -- $mb; [ "${2:-}" = MB ] && [ "$1" -gt "${MEMORY_LIMIT_MB:-10000}" ] && { echo "memory limit: $1 MB at ${i}s"; break; }; fi
done
[ -n "${pid:-}" ] && kill "$pid" 2>/dev/null; sleep 3; launchctl bootout gui/$(id -u)/carrots.test 2>/dev/null
echo "memory: $(tr '\n' ';' < "$O/memory.txt" 2>/dev/null)"; launchctl print gui/$(id -u)/carrots.test 2>/dev/null | grep "last exit"; ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | head -2
R
rsync -a "air:$dest/build/macplayer/air/$label/" "$out/"; grep '^macplayer: frame=' "$out/player.log" | tail -5; tail -5 "$out/run.log" | cut -c1-200
