#!/bin/bash
# One-command, resumable build of the native Mac player from a fresh clone on any Apple Silicon Mac (macOS 14+).
# No Steam client, account, license check or network at play time; only Unity's public player package and DAISY are fetched.
#
#   native/bootstrap.sh [--force]
#
# Put the game's Windows files in game/ (or symlink game/ to a copy of the game folder) first:
#   Quadrillion_Carrots.exe, UnityPlayer.dll, GameAssembly.dll, baselib.dll, Quadrillion_Carrots_Data/, ...
# Needs: Xcode command-line tools, Homebrew (uv, llvm are installed if missing), ~15 GB free disk.
# Every finished step leaves a marker in build/.bootstrap/; rerun to resume, --force redos everything.
set -euo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; cd "$R"
FORCE=0; [ "${1:-}" = --force ] && FORCE=1
B="$R/build"; M="$B/.bootstrap"; mkdir -p "$M"
say() { printf '\n== %s\n' "$*"; }
die() { echo "bootstrap: $*" >&2; exit 1; }
step_done() { [ "$FORCE" = 0 ] && [ -f "$M/$1" ]; }
mark_done() { date > "$M/$1"; }

[ "$(uname -s)" = Darwin ] || die "the Mac player needs macOS"
[ "$(uname -m)" = arm64 ] || die "the Mac player needs an Apple Silicon Mac (arm64)"
[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 1)" = 1 ] || die "not an ARM64 host"
xcode-select -p >/dev/null 2>&1 || die "install Xcode command-line tools first: xcode-select --install"
command -v git >/dev/null && command -v curl >/dev/null || die "git and curl are required"

if ! command -v uv >/dev/null 2>&1 || ! brew --prefix llvm >/dev/null 2>&1; then
  command -v brew >/dev/null 2>&1 || die "install Homebrew (https://brew.sh), then rerun"
  say "installing uv and llvm with Homebrew"
  brew install uv llvm
fi
LLVM="$(brew --prefix llvm)/bin"
export LLVM
[ -x "$LLVM/llvm-pdbutil" ] || die "llvm-pdbutil not found in $LLVM (brew install llvm)"

say "checking the game files in game/"
missing=0
for f in Quadrillion_Carrots.exe UnityPlayer.dll GameAssembly.dll baselib.dll \
         Quadrillion_Carrots_Data/globalgamemanagers \
         Quadrillion_Carrots_Data/Plugins/x86_64/steam_api64.dll \
         Quadrillion_Carrots_Data/Plugins/x86_64/lib_burst_generated.dll; do
  [ -f "game/$f" ] || { echo "  missing: game/$f"; missing=1; }
done
[ "$missing" = 0 ] || die "put the game's Windows files in game/ (or symlink game/ to your copy). No Steam files are needed."

say "python environment: build/shaders/venv"
if [ ! -x "$B/shaders/venv/bin/python" ]; then
  mkdir -p "$B/shaders"
  uv venv --python 3.14 "$B/shaders/venv"
fi
uv pip install --quiet --python "$B/shaders/venv/bin/python" UnityPy==1.25.4 pefile capstone
export PATH="$B/shaders/venv/bin:$LLVM:$PATH"
export PYTHONDONTWRITEBYTECODE=1
# Shader translation is pure Python CPU work: one worker per core, capped on small-memory Macs.
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"
[ "$JOBS" -gt 8 ] && JOBS=8
[ "$(sysctl -n hw.memsize)" -le $((9 * 1024 * 1024 * 1024)) ] && [ "$JOBS" -gt 4 ] && JOBS=4

if ! step_done unity; then
  say "Unity 6000.6.11f1 macOS ARM64 player"
  native/tools/get_unity_player.sh
  mark_done unity
fi

if [ ! -d build/daisy-src/.git ]; then
  say "DAISY v1.3 (patched)"
  mkdir -p build
  git clone https://github.com/nullmoth/daisy build/daisy-src
  git -C build/daisy-src checkout -q ad7f83d
fi
if ! git -C build/daisy-src apply --reverse --check ../../native/patches/daisy-v1.3-carrots.diff >/dev/null 2>&1; then
  git -C build/daisy-src apply ../../native/patches/daisy-v1.3-carrots.diff || die "DAISY patch did not apply"
fi

if ! step_done symbols; then
  say "Unity symbols and C library copies (native/symbols.sh)"
  native/symbols.sh
  mark_done symbols
fi

if ! step_done shaders; then
  say "shaders: D3D11 -> Metal (native/shaders/macmetal.py, $JOBS parallel workers)"
  mkdir -p build/macshaders
  ( cd build/macshaders && ../shaders/venv/bin/python -I ../../native/shaders/macmetal.py convert ../../game/Quadrillion_Carrots_Data merged --jobs "$JOBS" )
  mark_done shaders
fi

if ! step_done lift; then
  say "lifting GameAssembly/baselib to ARM64 (DAISY; the long step, about an hour)"
  DAISY_OMIT=unityplayer.dll DAISY_SRC_ONLY=1 native/build.sh
  mark_done lift
fi

if ! step_done link1; then
  say "Mac player: first link and IL2CPP call signatures"
  python3 native/macplayer/build.py --urp
  mark_done link1
fi

if ! step_done burst; then
  say "IL2CPP method table and Burst lift"
  bash native/macplayer/abi.sh ../tools/methods.py
  python3 native/burst/burstlib.py
  mark_done burst
fi

say "Mac player: final link"
python3 native/macplayer/build.py --urp
mark_done player

say "Done. Install and play: native/mac.sh"
