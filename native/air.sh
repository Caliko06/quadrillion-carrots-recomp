#!/bin/bash
# Run the Mac player on the MacBook Air (ssh air), in the background graphics session of its user: nothing shows on any screen.
#   [LAB=build/lab/<name>] native/air.sh [--nosync] <label> [NAME=value ...]     result in build/testruns/air/<label>/
# No Steam needed: the Mac player uses its local Steam backend.
# SCRIPT=<name> picks what is played (native/tools/scripts, drive.m draws off screen and takes the pictures).
# SECONDS_LIMIT (60), MEMORY_LIMIT_MB (10000: the game is stopped above it). Sound muted, Steam offline/read-only.
set -eu
cd "$(dirname "$0")/.."
dest=RE-CARROTS${LAB:+/build/lab/$(basename "$LAB")}   # LAB=build/lab/<name>: that engineer's own copy, also on the Air
ssh air "mkdir -p $dest/build"
if [ "${1:-}" = --nosync ]; then shift; else
  rsync -a --delete --exclude unity.asm --exclude /obj --exclude /src --exclude /macplayer/home --exclude /macplayer/air --exclude /macplayer/obj --exclude /macplayer/src --exclude '*.png' --exclude '*.tsv' --exclude 'player.log' "${LAB:-.}/build/macplayer" "air:$dest/build/"
  rsync -a --exclude /native/build --exclude node_modules "${LAB:-.}/native" armhost "air:$dest/"; fi
label=$1; shift; out=build/testruns/air/${LAB:+$(basename "$LAB")-}$label; mkdir -p "$out"
ssh air 'bash -s' -- "$dest" "$label" "$@" <<'R'
set -u
dest=$1; label=$2; shift 2; cd ~/"$dest/build/macplayer" || exit 1
for v in "$@"; do export "$v"; done
job=carrots.test; args=(-screen-fullscreen 0 -screen-width "${MAC_WIDTH:-1920}" -screen-height "${MAC_HEIGHT:-1080}")
if [ -n "${BLIND:-}" ]; then job=carrots.$$; args=(-batchmode -nographics)   # BLIND=1: no GPU, little memory, any number at once
else
  until mkdir ~/RE-CARROTS/.turn 2>/dev/null; do p=$(cat ~/RE-CARROTS/.turn/pid 2>/dev/null); [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null && rm -rf ~/RE-CARROTS/.turn; sleep 2; done   # 16 GB: one game with graphics at a time
  echo $$ > ~/RE-CARROTS/.turn/pid; trap 'rm -rf ~/RE-CARROTS/.turn' EXIT; fi
 R=$PWD; O=$R/air/$label; rm -rf "$R/air/${label:?}"; mkdir -p "$O" home/Library/Logs
ln -sfn "$R/UnityPlayer.app/Contents/Resources/Data" data/Quadrillion_Carrots_Data
env_xml=""; seen=""; for v in "$@"; do seen="$seen ${v%%=*}"; env_xml+="<key>${v%%=*}</key><string>${v#*=}</string>"; done; for v in UNITY_USE_METAL_DISPLAY_LINK=1 $([ -n "${SIM:-}" ] && echo "MAC_INSERT=$R/sim.dylib" || echo "MAC_INSERT=$R/drive.dylib") $([ -n "${SIM:-}" ] || echo "DRIVE=$HOME/$dest/native/tools/scripts/${SCRIPT:-farm}.txt") DRIVE_OUT="$O" MAC_BOX="$O/box.bin" HOME="$R/home" CFFIXED_USER_HOME="$R/home" W64_ROOT="$R/data" W64_MUTE=1 MAC_LOG="$O/player.log" DAISY_STEAMCLIENT="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib" "$@" ${SIM:+"SIM=$HOME/$dest/native/tools/scripts/sim-$SIM.txt"}; do
  k=${v%%=*}; case " ${seen:-} " in *" $k "*) continue;; esac; seen="${seen:-} $k"   # a NAME=value given to air.sh replaces the default
  env_xml+="<key>$k</key><string>${v#*=}</string>"; done
cat > "$O/job.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>$job</string><key>RunAtLoad</key><true/><key>ProcessType</key><string>Interactive</string>
<key>ProgramArguments</key><array><string>$R/UnityPlayer.app/Contents/MacOS/Carrots</string>$(printf "<string>%s</string>" "${args[@]}")</array>
<key>WorkingDirectory</key><string>$R</string><key>StandardOutPath</key><string>$O/run.log</string><key>StandardErrorPath</key><string>$O/run.log</string><key>EnvironmentVariables</key><dict>$env_xml</dict></dict></plist>
P
launchctl bootout gui/$(id -u)/$job 2>/dev/null; launchctl bootstrap gui/$(id -u) "$O/job.plist" || exit 2
for ((i=1;i<=${SECONDS_LIMIT:-60};i++)); do
  sleep 1; pid=$(launchctl print gui/$(id -u)/$job 2>/dev/null | sed -n "s/^.pid = //p"; true); [ -n "$pid" ] || { [ $i -gt 5 ] && { echo "ended at ${i}s"; break; }; continue; }
  if ((i%3==0)); then mb=$(footprint "$pid" 2>/dev/null | sed -n 's/.*Footprint: \([0-9]*\) \(.B\).*/\1 \2/p'); echo "$i $mb" >> "$O/memory.txt"
    set -- $mb; [ "${2:-}" = MB ] && [ "$1" -gt "${MEMORY_LIMIT_MB:-10000}" ] && { echo "memory limit: $1 MB at ${i}s"; break; }; fi
done
[ -n "${pid:-}" ] && kill "$pid" 2>/dev/null; sleep 3; launchctl bootout gui/$(id -u)/$job 2>/dev/null
echo "memory: $(tr '\n' ';' < "$O/memory.txt" 2>/dev/null)"; launchctl print gui/$(id -u)/$job 2>/dev/null | grep "last exit"; ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | head -2
R
rsync -a "air:$dest/build/macplayer/air/$label/" "$out/"; grep '^macplayer: frame=' "$out/player.log" | tail -5; tail -5 "$out/run.log" | cut -c1-200
