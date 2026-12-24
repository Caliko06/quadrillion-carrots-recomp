# Mac player — official Unity ARM64 player + lifted Windows IL2CPP

This folder is the active port route. The supported path from a fresh clone is
`native/bootstrap.sh` at the repository root (see the root README). The steps it
automates, from the repository root with the Unity 6000.6.11f1 macOS ARM64
player in `build/unity-mac`, the output of `native/build.sh`
(`DAISY_SRC_ONLY=1 DAISY_OMIT=unityplayer.dll`), the converted shaders in
`build/macshaders/merged`, and Python with `pefile`/`capstone` plus the UnityPy
venv described in `native/shaders/README.md`, are:

```sh
python3 native/macplayer/build.py --urp    # first pass: creates build/macplayer and GameAssembly.dylib
bash native/macplayer/abi.sh ../tools/methods.py
python3 native/burst/burstlib.py           # needs build/macplayer/methods.txt from the step above
python3 native/macplayer/build.py --urp    # picks up build/burst/lib_burst_generated.bundle
MAC_FARM=1 native/macplayer/run.sh         # muted off-screen-lab-style run on this Mac (see run.sh)
```

`build.py` links twice by design. The first library lets the game's own IL2CPP read
its metadata and generate the mixed-call signatures (`signatures.inc`, written by
`signatures.py` through `abi.py`); the second link includes them. `build.py` keeps
the lifted modules Steam (local offline API), baselib, GameAssembly and the
executable image for the process identity. `UnityPlayer` and Metal run in the
official macOS player. The module table matches the DAISY lift of this game, and
the cache in `build/macplayer` depends on that lift and on the original data.

`run.sh` uses a local copy of the save, mutes audio output (it is still mixed and
measured), runs with the in-process Steam layer (no Steam client, account or
license), and stops the process at the end. Without `MAC_FARM=1` it runs manually for `SECONDS_LIMIT`
seconds (32 by default). Scene indices printed at build time match `loaded=` in
`build/macplayer/player.log`. Frames are the real presented frames under `glass`.

By default `build.py` asks for the built-in pipeline. `--urp` restores the
original URP references in the clone and is what the installed app uses. Burst:
`python3 native/burst/burstlib.py` lifts `lib_burst_generated.dll` (SSE2 variant)
to `build/burst/lib_burst_generated.bundle`, which `build.py` installs in
`Contents/PlugIns`. Jobs run natively; direct calls from managed code stay in
IL2CPP.

## Installing

- Fresh install to a self-contained folder and open it: `native/mac.sh`
  (`--open` just opens it, `--install` installs without opening).
- Updating an installation in `~/Library/Application Support/QuadrillionCarrots-Mac/`:
  build, then `native/macplayer/install.sh`. It refuses while the game is open,
  backs up and compares the save, keeps the previous app under `aside/`, and
  swaps atomically. `install.sh --check` compares the installed app with
  `build/macplayer` without touching anything (`installed = build <id>`).

## Testing and lab

- `native/tools/drive.sh` compiles `drive.dylib` and `gpulab.dylib` (the lab
  tools injected with `MAC_INSERT`).
- `native/macplayer/offscreen.sh <label> [NAME=value ...]` runs the built player
  off-screen on this Mac through a `launchd` job with `drive.dylib` (no window on
  any display; `SCRIPT=smoke` for the menu only, `SCRIPT=farm` for gameplay when
  `home/` has a save). Results go to `build/testruns/local/<label>/`.
- `native/air.sh [--nosync] <label> [NAME=value ...]` copies the player to the
  second Mac (`ssh air`, repo at `~/RE-CARROTS`) and runs it in that machine's
  graphics session with the off-screen driver; results land in
  `build/testruns/air/<label>/`. `SCRIPT=<name>` chooses
  `native/tools/scripts/<name>.txt`. `MAC_INSERT`, `DRIVE_OUT`, `MAC_BOX`,
  `SECONDS_LIMIT` and `MEMORY_LIMIT_MB` are set by the script and can be
  overridden.
- `native/macplayer/session.py` summarizes a recorded session
  (`sessions/<date>/box.bin`) even while the game runs or after a crash.
- `native/macplayer/fork.sh <name>` makes a copy-on-write lab copy of the whole
  port under `build/lab/<name>` to experiment without touching the installed app.

Useful environment switches, read by the launcher and `Startup.dylib`:
`MAC_NOSHADERCACHE=1`, `MAC_SHADERS_FROZEN=1`, `MAC_SHADERS_RECORD=1`,
`MAC_NOMETALOPT=1`, `MAC_NOZFAR=1`, `MAC_NOMEMORYLESS=1`, `MAC_NOPRIVATERT=1`,
`MAC_NOGLASS=1`, `MAC_NOPACE=1`, `MAC_STATS=1`, `MAC_CBTRACE=1`,
`MAC_LOWMEM=1`, `MAC_TIER=m1|m2`, `W64_MUTE=1`.

## Updating to a new game build

With the previous version in `build/game-<id>` and the new one in `game/` (the
installed app has the shaders already converted):

```sh
DAISY_OMIT=unityplayer.dll DAISY_SRC_ONLY=1 native/build.sh      # no Windows engine: the Mac player does not use it
(cd build/macshaders && ../shaders/venv/bin/python -I ../../native/shaders/update.py ../game-<id>/Quadrillion_Carrots_Data \
  "<installed app>/Contents/Resources/Data" ../../game/Quadrillion_Carrots_Data merged)   # copies unchanged shaders
python3 native/burst/burstlib.py && python3 native/macplayer/build.py --urp
bash native/macplayer/abi.sh ../tools/methods.py && bash native/tools/drive.sh   # names for this build; see drive.m for "Continue"
native/tools/airsync.sh upd && LAB=build/lab/upd native/air.sh --nosync <label> SCRIPT=update SECONDS_LIMIT=46   # test on the lab Mac
native/macplayer/install.sh   # backs up the save, keeps the old app, installs; --check compares
```

Addresses that depend on the build come from `native/tools/guestaddr.py` by byte
pattern; if it does not find exactly one match it stops. Move `build/macplayer`
aside before starting. The obfuscated name of "Continue" in the menu changes with
every build (`MenuScreen::dgp` in 27552034, `ddx` in 27417433): `drive.m` calls
the current name and reports a missing method instead of crashing. Find the new
one with `gamedis.py` (the parameterless method that calls `StartGameAsync` with
mode 0) and update the scripts. The game's collector is kept
off until the menu (`gcboot.h`); without that, build 27552034 frees live objects
while starting. A shader with identical bytes gives the same conversion (72 of 72
compared between 27417433 and 27552034).
