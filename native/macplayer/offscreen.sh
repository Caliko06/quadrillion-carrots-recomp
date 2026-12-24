#!/bin/bash
# Run the built Mac player off-screen on this Mac (no window on any display); no ssh or second machine needed.
#   native/macplayer/offscreen.sh <label> [NAME=value ...]
#   SCRIPT=<name>      script under native/tools/scripts/ (default farm; "continue" scripts need a save in home/)
#   SECONDS_LIMIT=60   how long the game may run
#   MEMORY_LIMIT_MB    stop above this footprint (default 10000)
#   BLIND=1            -batchmode -nographics (no GPU)
#   MAC_WIDTH/MAC_HEIGHT (default 1920x1080)
# Results: build/testruns/local/<label>/ (player.log, box.bin, run.log, *.png)
set -eu
R="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$R"
M="$R/build/macplayer"
[ -x "$M/UnityPlayer.app/Contents/MacOS/Carrots" ] || { echo "offscreen: missing build/macplayer (run native/bootstrap.sh first)" >&2; exit 1; }
[ -f "$M/drive.dylib" ] && [ "$M/drive.dylib" -nt "$R/native/tools/drive.m" ] || native/tools/drive.sh
label="${1:?usage: native/macplayer/offscreen.sh <label> [NAME=value ...]}"; shift
out="$R/build/testruns/local/$label"; rm -rf "$out"; mkdir -p "$out" "$M/home/Library/Logs"
job="carrots.local.$$"
args=(-screen-fullscreen 0 -screen-width "${MAC_WIDTH:-1920}" -screen-height "${MAC_HEIGHT:-1080}")
if [ -n "${BLIND:-}" ]; then args=(-batchmode -nographics); fi
# Defaults (air.sh's lab environment); NAME=value arguments override them.
defaults=(
  "UNITY_USE_METAL_DISPLAY_LINK=1"
  "MAC_INSERT=$M/drive.dylib"
  "DRIVE=$R/native/tools/scripts/${SCRIPT:-farm}.txt"
  "DRIVE_OUT=$out"
  "MAC_BOX=$out/box.bin"
  "HOME=$M/home"
  "CFFIXED_USER_HOME=$M/home"
  "W64_ROOT=$M/data"
  "W64_MUTE=1"
  "MAC_LOG=$out/player.log"
)
env_keys=""; env_xml=""
for v in "$@" "${defaults[@]}"; do
  k="${v%%=*}"; case " $env_keys " in *" $k "*) continue;; esac
  env_keys="$env_keys $k"; env_xml+="<key>$k</key><string>${v#*=}</string>"
done
# Arguments after the overrides replace defaults only when given as NAME=value; other args are ignored here.
cat > "$out/job.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>$job</string><key>RunAtLoad</key><true/><key>ProcessType</key><string>Interactive</string>
<key>ProgramArguments</key><array><string>$M/UnityPlayer.app/Contents/MacOS/Carrots</string>$(printf "<string>%s</string>" "${args[@]}")</array>
<key>WorkingDirectory</key><string>$M</string><key>StandardOutPath</key><string>$out/run.log</string><key>StandardErrorPath</key><string>$out/run.log</string>
<key>EnvironmentVariables</key><dict>$env_xml</dict></dict></plist>
P
uid="$(id -u)"
launchctl bootout "gui/$uid/$job" 2>/dev/null || true
launchctl bootstrap "gui/$uid" "$out/job.plist" || { echo "offscreen: launchctl bootstrap failed" >&2; exit 2; }
pid=""
for ((i=1;i<=${SECONDS_LIMIT:-60};i++)); do
  sleep 1
  pid=$(launchctl print "gui/$uid/$job" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1 || true)
  [ -n "$pid" ] || { [ "$i" -gt 5 ] && { echo "ended at ${i}s"; break; }; continue; }
  if ((i % 3 == 0)) && command -v footprint >/dev/null 2>&1; then
    mb=$(footprint "$pid" 2>/dev/null | sed -n 's/.*Footprint: \([0-9]*\) \(.B\).*/\1 \2/p' || true)
    echo "$i $mb" >> "$out/memory.txt"
    set -- $mb
    if [ "${2:-}" = MB ] && [ "${1:-0}" -gt "${MEMORY_LIMIT_MB:-10000}" ]; then echo "memory limit: $1 MB at ${i}s"; break; fi
  fi
done
[ -n "$pid" ] && kill "$pid" 2>/dev/null || true
sleep 2
launchctl bootout "gui/$uid/$job" 2>/dev/null || true
echo "memory: $(tr '\n' ';' < "$out/memory.txt" 2>/dev/null || true)"
grep -E '^macplayer: frame=|^loaded=|offline backend|initialized' "$out/player.log" 2>/dev/null | tail -6 || true
ls -1 "$out" | tr '\n' ' '; echo
