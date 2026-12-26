# quadrillion-carrots-recomp

Native Apple Silicon port of **Quadrillion Carrots** (Unity 6000.6.11f1, IL2CPP, game build 27552034) and the static recompilation toolkit behind it. No Steam client, account, sign-in, or network is used to play or build it.

## Download and play

Prebuilt `Quadrillion Carrots.app` for Apple Silicon Macs. Pick either route; both install the same self-contained app (about 3.5 GB, game data inside). No Steam, account, network connection, Xcode, or Homebrew is needed to play.

### Option A: one-line installer (recommended)

Open Terminal and run:

```sh
curl -fsSL https://raw.githubusercontent.com/Caliko06/quadrillion-carrots-recomp/main/native/install_release.sh | bash
```

To open Terminal: press `Cmd+Space`, type `Terminal`, then press Return (or click Terminal in the Dock). The script downloads `QuadrillionCarrots-macOS-arm64.dmg` from the [latest release](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest), checks it against `SHA256SUMS`, installs `Quadrillion Carrots.app` to `/Applications` (or `~/Applications`), removes the quarantine attribute, and opens the game. Because the DMG is fetched with `curl` and not through a browser, the Gatekeeper warning does not appear.

### Option B: DMG drag

1. Click [QuadrillionCarrots-macOS-arm64.dmg](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest/download/QuadrillionCarrots-macOS-arm64.dmg) to download it (also listed under Assets on the [latest release](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest)).
2. Open the downloaded DMG and drag **Quadrillion Carrots** onto the **Applications** folder. If you are not an administrator, drag it to your own `~/Applications` folder (or run it from Downloads) instead.
3. Open **Quadrillion Carrots** from Applications.

The app is ad-hoc signed, not notarized by Apple, and there is no Apple Developer ID. On first launch from a browser download, macOS blocks it: click **Done** (not **Move to Trash**), open **System Settings > Privacy & Security > Security**, click **Open Anyway**, confirm **Open**, and authenticate with Touch ID or your password. On macOS 15 and later, right-click > Open no longer bypasses this. It is needed once per copy. The DMG includes the same steps in `COMO ABRIR.txt` (Spanish and English).

### Click count

Clicks are physical mouse clicks, starting with the browser already on this README or the latest release page.

| Route | Clicks | What they are | Extra | Gatekeeper dialog on first launch |
|---|---|---|---|---|
| Option A: curl installer | 1 to 3 | Copy the command (1), open Terminal (0 via Spotlight, 1 from the Dock), paste and press Return | None | No |
| Option B: DMG drag | 14 to 15 | Download link (1), open Downloads (1), open the DMG (2), drag to Applications (1), open Applications (1), open the app (2), dismiss the warning (1), Apple menu (1), System Settings (1), Privacy & Security (1), Open Anyway (1), confirm (1), Open (1) | Touch ID or password once | Yes |

Option A is 1 click with Terminal via Spotlight and the code block copy button, 2 if Terminal is opened from the Dock, and up to 3 if you select the command by hand or click into Terminal to paste. Option B drops by one click if System Settings is already open (and by one more if a double-click counts as one action). Full notes and troubleshooting: [docs/INSTALL.md](docs/INSTALL.md).

### Requirements

- Apple Silicon Mac (M1 or newer; tested on M4 and M5) on macOS 14 or later. Intel Macs are not supported.
- About 6 GB free disk space during install (1.5 GB DMG plus 3.5 GB app; delete the DMG afterward to reclaim it). The installed app is about 3.5 GB.
- 8 GB RAM is supported by the low-memory tier, but the game will swap: the measured world footprint was 8.5 GB on a 16 GB M4. Render size is capped at 1920 on M4, 1600 on base M2, and 1280 on base M1 and machines with 9 GB or less. 16 GB is recommended.
- No Steam, account, network connection, Xcode, or Homebrew for players.

### First run, saves, and offline use

- Saves, logs, and learned shaders go to `~/Library/Application Support/QuadrillionCarrots-Mac`. Session recording is off by default; set `MAC_RECORD=1` to opt in.
- The game runs offline. The in-process Steam layer is local only: no achievements, cloud saves, or online features.
- First launch hitches: measured 3 to 4 seconds of accumulated main-thread stalls in the first 22 seconds, with individual frames of 0.2 to 0.9 seconds (pipeline archive loading, audio decode, first NavMesh spawn). See [Results](#results).
- Game build: 27552034.

### Uninstall

1. Quit the game, then drag `/Applications/Quadrillion Carrots.app` to the Trash (or `~/Applications/Quadrillion Carrots.app` if the installer used that location).
2. Optional, to remove saves, logs, and caches: `rm -rf ~/Library/Application\ Support/QuadrillionCarrots-Mac`

## What this is

The Windows x86-64 game code is lifted ahead of time to ARM64 and runs inside the official macOS ARM64 Unity player, with the game's Direct3D 11 shaders translated to Metal. No emulator or runtime translation is in the hot path.

**No Steam, at all.** No Steam client, account, sign-in, license check, appmanifest or network is used to build or play. The lifted runtime answers the game's Steam API calls in-process with its own local implementation (`w64/steam64.m` in the DAISY patch): ownership, user id, stats and achievements are fixed local answers, and no Steam library is loaded.

> **Source repository vs. release app.** The source tree does not contain game files; put the game's Windows files in `game/` (ignored by git) to build from source. The prebuilt release app bundles the game's data files so players do not need a separate copy to run it. The game's files belong to their respective owners; see [License and notice](#license-and-notice).

## Results

![Quadrillion Carrots main menu running natively on Apple Silicon](docs/screens/menu.jpg)
![Quadrillion Carrots farm gameplay running natively on Apple Silicon](docs/screens/farm.jpg)

Measured on a Mac mini **Apple M4** (10-core GPU, 16 GB unified memory), 1920x1080, URP **High**, render scale 100%, shadow map 1024, using the installed Mac player (game build 27552034):

| Metric | Measured |
|---|---|
| Average frame rate, 20.4 min session (73,100 frames) | **59.7 fps** |
| Frame interval | p50 16.7 ms, p99 17.1 ms |
| GPU busy | 85% p50, 95% p90 |
| Whole-chip GPU power (session average) | 7.8 W |
| Main-thread CPU | 6.5 ms p50, 8.4 ms p99 |
| Memory footprint (`phys_footprint`) | 8.5–8.6 GB in the world |
| Cold start to first frame | 5.1–6.8 s |

Honest limits, from the same sessions and lab measurements:

- The GPU is close to saturated. A 2026-12-18 session at shadow map 2048 ran 55–60 fps for 8 minutes, then settled at 45–51 fps once late-game foliage filled the view (GPU busy 99–100%). In the off-screen lab, the foliage alpha-test shader cost 16.5 ms of a 37.2 ms frame in ablation, and removing its `discard` cut the 4096 shadow pass from 18.9 ms to 2.4 ms. Shrinking the shadow map is what the installed build uses: 1024 instead of 2048 (59.7 vs 53.1 fps in the same session setup); 4096 → 2048 had already measured about 1/255 average image difference.
- Starting the game still hitches: 3–4 s of accumulated main-thread stall in the first 22 s, with individual frames of 0.2–0.9 s (PSO archive loading, audio decode, first NavMesh spawn). It is measured and documented, not fixed.
- The code is plain ARM64 and scales by chip and RAM tier: `launch.c` caps the render size at 1920 on M4, 1600 on base M2 and 1280 on base M1 and ≤9 GB machines (`MAC_TIER=m1|m2` overrides), and enables a low-memory tier on ≤9 GB Macs. It has been played on an M4 16 GB; an 8 GB M1 was not tested, and its 8.5 GB world footprint on the M4 means an 8 GB machine will swap.
- Two of 46,363 pixel shaders fail to translate (`sampleinfo`, `u1 in texture`); 7,534/7,534 vertex and 59/59 compute programs translate.
- The in-process Steam layer is local only: no achievements, cloud saves or online features.

## From a fresh clone

You need an Apple Silicon Mac (M1 or newer, macOS 14+), Xcode command-line tools, Homebrew, and the game's Windows files in `game/`. Put a copy (or a symlink) of the game folder there:

```text
game/Quadrillion_Carrots.exe
game/UnityPlayer.dll
game/GameAssembly.dll
game/baselib.dll
game/Quadrillion_Carrots_Data/
```

No `steamapps/`, Steam installation or account is needed. For the tested build `27552034`, MD5 checksums of the four files:

| File | MD5 |
|---|---|
| `GameAssembly.dll` | `e85570279e8aae4462027f0f9b3b9d2d` |
| `UnityPlayer.dll` | `2a6d767b8437c5bbfbc170757ec6064c` |
| `baselib.dll` | `87429a5aac9f2dd195b84bebd91ec7c1` |
| `Quadrillion_Carrots.exe` | `0d0bda2ee784b5196365510718420f65` |

Then:

```sh
git clone https://github.com/Caliko06/quadrillion-carrots-recomp
cd quadrillion-carrots-recomp
native/bootstrap.sh     # one command; resumable, run it again if interrupted
native/mac.sh           # installs native/build/mac/Quadrillion Carrots.app and opens it
```

`native/bootstrap.sh` is idempotent and does the whole pipeline, leaving a marker per finished step in `build/.bootstrap/` (`--force` redoes everything):

1. Creates a Python 3.14 virtualenv in `build/shaders/venv` with `UnityPy==1.25.4`, `pefile`, `capstone` (installs Homebrew `uv`/`llvm` if missing).
2. Downloads the official Unity 6000.6.11f1 macOS ARM64 IL2CPP module (~756 MB) from Unity's public CDN with `native/tools/get_unity_player.sh`, checks its SHA-256, extracts `UnityPlayer.app` to `build/unity-mac/macos_arm64_player_nondevelopment_il2cpp/`.
3. Clones DAISY v1.3 at `ad7f83d` into `build/daisy-src` and applies `native/patches/daisy-v1.3-carrots.diff`.
4. Runs `native/symbols.sh` (Unity's public symbol server → `build/symbols/UnityPlayer.sym`, `crt.txt`).
5. Converts the game's D3D11 shaders to Metal into `build/macshaders/merged` (`native/shaders/macmetal.py`).
6. Lifts `GameAssembly.dll` and `baselib.dll` to ARM64 with DAISY (`DAISY_OMIT=unityplayer.dll DAISY_SRC_ONLY=1 native/build.sh`; the long step, about an hour on an M4).
7. Runs the first Mac player link (`native/macplayer/build.py --urp`), which reads the game's own IL2CPP metadata and generates the typed call-signature table.
8. Dumps every IL2CPP method (`native/macplayer/abi.sh ../tools/methods.py`) and lifts the Burst library (`native/burst/burstlib.py`).
9. Links the final `build/macplayer/UnityPlayer.app`.

**Verified from a clean clone:** 2026-12-24, fresh `git clone` of this repository at commit `ba8e610` on the Mac mini M4 (16 GB), with only `game/` pointed at a local copy of the game. `native/bootstrap.sh` ran end to end; results and timings are recorded in [docs/VERIFIED.md](docs/VERIFIED.md).

## The two routes in this repository

| Route | Where | How it runs | State |
|---|---|---|---|
| **Mac player** (recommended, actively used) | `native/macplayer/`, `native/mac.sh`, `native/bootstrap.sh`, `native/burst/`, `native/shaders/macmetal.py` | Official Unity ARM64 `UnityPlayer` + lifted `GameAssembly`/`baselib`/Steam-API modules as `GameAssembly.dylib` + injected `Startup.dylib` + Metal/URP. In-process Steam layer; no Steam app needed. | Installed and played on M4 (build 27552034). Numbers above. |
| **DAISY standalone** | `native/build.sh`, `native/play.sh`, `native/relink.py`, `native/testrun.sh`, `native/patches/` | Whole game, including DAISY's own Windows runtime and Direct3D 11 over Metal, lifted to ARM64. Same in-process Steam layer. | 60 fps in menu and farm at 1080p on base M4 (earlier milestone). |

## How the Mac player fits together

```text
Your copy of Quadrillion Carrots in game/ (ignored by git)
│
├─ GameAssembly.dll, baselib.dll, steam_api64.dll          game logic (IL2CPP, x86-64)
│    DAISY v1.3 + native/patches/daisy-v1.3-carrots.diff    ahead-of-time lift to C / ARM64
│    native/macplayer/bridge.c, unwind.cpp                  IL2CPP ABI bridge and typed callbacks
│    native/macplayer/abi.py, signatures.py                 real signatures read from the game's IL2CPP metadata
│    w64/steam64.m (DAISY patch)                            Steam API answered in-process, no Steam
│    → GameAssembly.dylib
│
├─ Plugins/x86_64/lib_burst_generated.dll                  Burst jobs (x86-64)
│    native/tools/lift.py (Capstone → C) + native/burst/    lifted to ARM64
│    → lib_burst_generated.bundle
│
├─ Quadrillion_Carrots_Data (shader assets)                D3D11 / DXBC
│    native/shaders/macmetal.py                             offline conversion to Metal (platform 14)
│    → build/macshaders/merged
│
└─ Official Unity 6000.6.11f1 macOS ARM64 player           Metal, UI, audio, scene loading
     + Startup.dylib (native/macplayer/bootstrap.m + headers)
     + launch.c launcher → "Quadrillion Carrots.app"
```

`Startup.dylib` is where most of the port lived after the first playable build:

- **`shadercache.h`** — replaces `newLibraryWithSource:` with a SHA-256 index of compiled libraries and looks pipelines up in `MTLBinaryArchive` buckets. Missing libraries and render/compute pipelines are compiled at run time, then serialized and appended to user-owned archives in `~/Library/Application Support/QuadrillionCarrots-Mac/Shaders/` so game updates never wipe what was learned.
- **`metalopt.h`** — depth-only shadow pipeline optimization (drops the fragment stage on audited shadow shaders), private render targets, memoryless depth/stencil storage, companion far-cascade PSOs built off the render thread.
- **`glass.h` + `pacing.h`** — frames render into the player's own textures and are presented when the GPU command buffer completes; the pacing layer measures latency and queue depth.
- **`bridge.c`, `signatures.py`, `unwind.cpp`** — every `il2cpp_*` import is routed into the lifted image. Calls whose ABI differs between Windows x64 and AAPCS64 (floats, doubles, bytes/bools, more than 8 arguments, struct returns) get typed wrappers generated from the game's own IL2CPP type information. Managed exceptions never cross ARM64 frames.
- **`vquery.h` + `gcboot.h`** — `VirtualQuery` returns whole mappings so the collector's stack walk drops from 1,063,051 calls at start to 245; incremental collection is held off until the menu, because build 27552034 frees live objects while starting (7 of 7 starts fail without it; root cause unknown).
- **`launch.c`** — installs the environment (own save folder), caps the render size by Apple Silicon tier (1920 on M4, 1600 on base M2, 1280 on base M1 and ≤9 GB machines), pipes logs through a child process so no game thread waits on disk, and runs each session in its own folder with up to 12 kept.
- **`blackbox.h` + `session.py`** — an mmap'd flight recorder written from inside the game: per-frame timings, inputs, focus, managed/engine events, stalls over 30 ms with stacks, saves, memory, GPU busy, whole-chip GPU/CPU/DRAM watts from IOReport's Energy Model, command-buffer timeline (opt-in) and a flicker detector. `session.py` reads a `box.bin` even after a crash or kill.
- **`input.h`** — raw mouse without acceleration or coalescing, matching Windows raw input.
- **In-process Steam layer** — `w64/steam64.m` provides the `SteamClient`/`SteamUser`/`SteamApps`/`SteamStats`/`SteamFriends`/`SteamUtils`/`SteamInput` interfaces the game asks for as local mock objects; `st_load()` in `w64/steamcore.h` always takes that path. No Steam client, account, sign-in, license or network is used.

More detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). The two Spanish working dossiers in [docs/](docs/) are historical snapshots (2026-12-18 and 2026-12-19) with the full measurements, dead ends and open questions.

## Repository map

| Path | What it is |
|---|---|
| `native/install_release.sh` | End-user installer: downloads the release DMG, verifies `SHA256SUMS`, installs to `/Applications` or `~/Applications`, removes quarantine, opens the game. |
| `native/release.sh` | Builds the self-contained release app and `QuadrillionCarrots-macOS-arm64.dmg` from a built tree. |
| `native/bootstrap.sh` | One-command resumable build from a fresh clone on Apple Silicon (steps below). |
| `native/macplayer/` | Mac player: IL2CPP bridge, `Startup.dylib` sources, launcher, Python build/session tools, installer. |
| `native/shaders/` | DXBC → Metal translation (`macmetal.py`), incremental game-update conversion (`update.py`), census/probe/extract research tools. |
| `native/burst/` | Lifts the game's Burst library to an ARM64 bundle, with its own runtime shim (`rt.c`) and dispatch resolver. |
| `native/tools/` | Reusable reverse-engineering toolkit: the x86-64 → C lifter with a portable CLI (`lift.py`), IL2CPP method/field dump (`methods.py`, `gamedis.py`, `callers.py`), symbol recovery from Unity's PDB server (`pdbsym.py`, `crtfind.py`), byte-pattern address lookup across game builds (`guestaddr.py`), the Unity player fetcher (`get_unity_player.sh`), and the off-screen lab (`drive.m`, `gpulab.m`, `probe.m`, `sim.m`, `passbench.m`, `socpower.c`). |
| `native/build.sh`, `native/play.sh`, `native/relink.py`, `native/testrun.sh` | DAISY standalone route: full lift, runtime relink, muted benchmark runs. |
| `native/patches/` | Patch against DAISY v1.3 (`ad7f83d`), including the in-process Steam layer; PolyForm Noncommercial, see [native/patches/README.md](native/patches/README.md). |
| `armhost/tools/`, `armhost/perf/` | Lab input/measurement helpers reused by `native/air.sh` and `native/testrun.sh` (the Wine/FEX route they came from was removed). |
| `docs/` | Architecture notes, verification record, screenshots, historical dossiers. |

## Manual build (what bootstrap runs)

Requirements: Apple Silicon Mac on macOS 14+, Xcode command-line tools, Homebrew, about 15 GB of free disk, and the better part of an hour for the lift. The commands are the same ones `native/bootstrap.sh` executes; run them only if you want to do a step by hand.

```sh
# 1. Tools and Python environment
brew install uv llvm
mkdir -p build/shaders
uv venv --python 3.14 build/shaders/venv
uv pip install --python build/shaders/venv/bin/python UnityPy==1.25.4 pefile capstone
export PATH="$PWD/build/shaders/venv/bin:$(brew --prefix llvm)/bin:$PATH"

# 2. Official Unity 6000.6.11f1 macOS ARM64 player (public CDN, sha256-checked)
native/tools/get_unity_player.sh

# 3. DAISY v1.3 + port patch
git clone https://github.com/nullmoth/daisy build/daisy-src
git -C build/daisy-src checkout ad7f83d
git -C build/daisy-src apply ../../native/patches/daisy-v1.3-carrots.diff

# 4. Unity symbols and C library copies
native/symbols.sh

# 5. Shaders: D3D11 -> Metal (build/macshaders/merged + convert-report.json)
mkdir -p build/macshaders
build/shaders/venv/bin/python -I native/shaders/macmetal.py convert \
  game/Quadrillion_Carrots_Data build/macshaders/merged --jobs 8

# 6. Lift GameAssembly/baselib to ARM64 (long; DAISY_SRC_ONLY stops after the lifted objects)
DAISY_OMIT=unityplayer.dll DAISY_SRC_ONLY=1 native/build.sh

# 7. First link: creates build/macplayer/UnityPlayer.app and GameAssembly.dylib, writes signatures.inc
python3 native/macplayer/build.py --urp

# 8. IL2CPP method table and Burst lift
bash native/macplayer/abi.sh ../tools/methods.py
python3 native/burst/burstlib.py
python3 native/macplayer/build.py --urp     # final link with build/burst/lib_burst_generated.bundle

# 9. Install and play
native/mac.sh
```

Notes:

- `native/symbols.sh` reads the PDB id from your `UnityPlayer.dll`, fetches Unity's public symbols, and finds the runtime's copies of C library functions.
- An earlier DAISY standalone run leaves the D3D11 shaders it actually bound in `native/build/daisy/learn`; pass `--used ../../native/build/daisy/learn` to `convert` to use the same slot assignment. Optional on a first build.
- `--urp` keeps URP (the route the installed app uses); without it the built-in pipeline is requested.
- `python3 native/macplayer/build.py` links twice by design: the first dylib lets the game's own IL2CPP read its metadata and generate the mixed-call signature table; the second link includes it.
- `native/mac.sh` installs the self-contained app to `native/build/mac/Quadrillion Carrots.app` (save folder under `native/build/mac/home`, seeded once from `build/save-backup` if present, sessions recorded in `native/build/mac/sessions/`) and opens it. `--open` opens what is installed; `--install` installs without opening.
- An existing install at `~/Library/Application Support/QuadrillionCarrots-Mac/` is updated with `native/macplayer/install.sh` (refuses while the game is open, backs up the save and previous app; its build label is a `GameAssembly.dll` hash or `CARROTS_BUILD_ID`). `native/macplayer/install.sh --check` compares without touching anything.

## Retargeting to another game or build

This is a working toolkit, not a one-click recompiler for arbitrary games. The parts that transfer are mechanisms, and they are the reason it is published:

1. **Lift only the managed game code; keep the official Unity player.** Game logic (`GameAssembly.dll`, IL2CPP C++) and Burst jobs are what get lifted. Unity's own ARM64 runtime does Metal, audio, scene loading and UI. That avoids reimplementing an engine and keeps the hot path native.
2. **Bridge by real signatures.** `native/macplayer/abi.py` reads every `il2cpp` internal call from the game's metadata (argument widths, float registers, stack arguments, bool cleanup). `signatures.py` turns that into typed ARM64 callbacks. Hard-coded register-level glue breaks silently; this table is generated per game.
3. **Translate shaders offline from the game's own serialized bindings.** `native/shaders/macmetal.py` turns D3D11 bytecode into Metal source with the constant-buffer layouts, texture/sampler slots, subpass remaps and compute threadgroup sizes Unity already serialized. `native/shaders/update.py` reuses converted shaders when their bytes did not change between game builds (72 of 72 produced identical output).
4. **Make addresses survive updates and keep names honest.** `native/tools/guestaddr.py` locates functions by byte patterns with exactly-one-match checks instead of absolute addresses. Obfuscated method names change every build (`MenuScreen::dgp` in 27552034, `ddx` in 27417433): `methods.py` dumps every current name and address, and the lab's `drive.m` reports a missing method instead of crashing when its hard-coded name is gone.
5. **Cache what costs hitches.** Pipelines and compiled shader libraries are keyed by source hash / descriptor and serialized into Metal binary archives; anything not seen before is learned during play and kept in Application Support.
6. **Measure with an in-process recorder.** `blackbox.h` is an mmap'd, crash-safe session recorder; `session.py` reconstructs FPS percentiles, GPU time, CPU time, stalls with symbols, power and memory. The optional off-screen lab (`native/air.sh`, `native/tools/drive.m`, `gpulab.m`) drives the game and ablates render passes with no display attached; it expects a second Mac reachable as `ssh air` with the repo at `~/RE-CARROTS` (edit the host, or use `native/macplayer/run.sh` on a single machine).

What is game- or build-specific and must change for another target: the module list and bridge assumptions (`build.py`, `bridge.c`), the `virtual` functions replaced in `Startup.dylib`, the byte patterns in `guestaddr.py` and the Burst CPU-level probe, the scene indices and method names in `native/tools/scripts/`, the shader translator version assumptions, and the module/symbol layout in `native/build.sh`.

### What "any ARM" means for this repository

The **toolkit** (lifter, shader translator, metadata tools) is portable: on Linux ARM64, `native/tools/lift.py` lifts the Windows x86-64 PE functions to C that clang compiles for AArch64 Linux, and `native/shaders/macmetal.py` produces the same Metal shader assets as on macOS (see [docs/VERIFIED.md](docs/VERIFIED.md)).

The **playable app** in this repository is macOS ARM64 because it links Apple's official Unity 6000.6.11f1 macOS ARM64 player (Metal, Cocoa, arm64e-agnostic Mach-O) and Mach-O injection (`DYLD_INSERT_LIBRARIES`). Unity does not ship an official Linux ARM64 desktop player. The lifted game code itself is plain AArch64 C; a different ARM OS (Windows on ARM, Linux ARM64, Android) would need its own Unity runtime/player and a bridge for that OS's ABI and graphics API. That is outside what this repo builds or verifies today.

## Updating to a new game build

The full checklist lives in [native/macplayer/README.md](native/macplayer/README.md). In short: lift the new `GameAssembly.dll` and `baselib.dll`, re-run `macmetal.py` (or `update.py` to copy unchanged shaders from the previous converted data), rebuild Burst and the Mac player, refresh method names with `abi.sh ../tools/methods.py`, and update the obfuscated method names the lab needs. Version-independent addresses come from `guestaddr.py`; it stops if a pattern does not match exactly once.

## License and notice

The original source code in this repository is MIT licensed; see [LICENSE](LICENSE). The source tree and git history do not include any part of Quadrillion Carrots; the game's binaries and data belong to their respective owners, and building from source requires your own copy of the game.

The prebuilt release (`QuadrillionCarrots-macOS-arm64.dmg`) is different: the app bundles the game's data files so it can run without a separate install. Those game files remain the property of their rights holders and are not licensed under this repository's MIT license. The release app is provided as-is for personal use by owners of the game; no license to redistribute the game is granted. No Steam component is included or used.

`native/patches/daisy-v1.3-carrots.diff` is a derived work of [DAISY](https://github.com/nullmoth/daisy) and is distributed under its license, **PolyForm Noncommercial 1.0.0** (Required Notice: Copyright (c) 2026 NullMoth Systems), not MIT. The release app includes code derived from DAISY and is distributed under those same noncommercial terms. DAISY, Unity, HLSLcc, UnityPy, Capstone and pefile are not bundled as source; see [NOTICE.md](NOTICE.md) for the component and license table. Review the DAISY terms before redistributing any binary you build from it.
