# quadrillion-carrots-recomp

Static recompilation toolkit and native Apple Silicon port of **Quadrillion Carrots** (Unity 6000.6.11f1, IL2CPP, Windows x86-64).

The Windows x86-64 game code is lifted ahead of time to ARM64 and runs inside the official macOS ARM64 Unity player, with the game's Direct3D 11 shaders translated to Metal. No emulator or runtime translation is in the hot path, and Steam is not needed to play.

![Quadrillion Carrots main menu running natively on Apple Silicon](docs/screens/menu.jpg)
![Quadrillion Carrots farm gameplay running natively on Apple Silicon](docs/screens/farm.jpg)

> **No game files are in this repository.** Quadrillion Carrots is the property of its authors and publisher. You need your own copy of the game (Steam app `5152560`, build `27552034`) to build, run or test anything here; see [License and notice](#license-and-notice).

## Results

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
- An 8 GB M1 was not tested. `launch.c` caps base M1/M2 and low-memory Macs at 1280/1600 px (`MAC_TIER` overrides) and enables a low-memory tier, but the world footprint is 8.5 GB on the M4, so an 8 GB machine will swap, and an M1 is not expected to hold 60 fps at 1080p.
- Two of 46,363 pixel shaders fail to translate (`sampleinfo`, `u1 in texture`); 7,534/7,534 vertex and 59/59 compute programs translate.
- The local Steam backend is offline and read-only: no achievements, cloud saves or online features.

## The three routes in this repository

| Route | Where | How it runs | State |
|---|---|---|---|
| **Mac player** (recommended, actively used) | `native/macplayer/`, `native/mac.sh`, `native/tools/air.sh`, `native/burst/`, `native/shaders/macmetal.py` | Official Unity ARM64 `UnityPlayer` + lifted `GameAssembly`/`baselib`/Steam DLLs as `GameAssembly.dylib` + injected `Startup.dylib` + Metal/URP. Offline Steam backend, no Steam app needed. | Installed and played on M4 (build 27552034). Numbers above. |
| **DAISY standalone** | `native/build.sh`, `native/play.sh`, `native/relink.py`, `native/testrun.sh`, `native/patches/` | Whole game, including DAISY's own Windows runtime and Direct3D 11 over Metal, lifted to ARM64. | 60 fps in menu and farm at 1080p on base M4 (earlier milestone). Needs Steam running with the owning account for saves. |
| **Wine + FEX + DXMT** | `armhost/`, `steam/`, `packaging/`, `Quadrillion Carrots.app` | Wine ARM64 + FEX translating x86-64 at run time, DXMT bringing D3D11 to Metal, real macOS Steam client. | First working route. About 28 fps at 4K High/100% on base M4; use 1080p or lower render scale (avoid exactly 50%: URP switches to nearest filtering). |

## How the Mac player fits together

```text
Your copy of Quadrillion Carrots in game/ (ignored by git)
│
├─ GameAssembly.dll, baselib.dll, steam_api64.dll          game logic (IL2CPP, x86-64)
│    DAISY v1.3 + native/patches/daisy-v1.3-carrots.diff    ahead-of-time lift to C / ARM64
│    native/macplayer/bridge.c, unwind.cpp                  IL2CPP ABI bridge and typed callbacks
│    native/macplayer/abi.py, signatures.py                 real signatures read from the game's IL2CPP metadata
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
- **`launch.c`** — installs the environment (offline Steam backend, read-only saves), caps the render size by Apple Silicon tier (1920 on M4, 1600 on base M2, 1280 on base M1 and ≤9 GB machines), pipes logs through a child process so no game thread waits on disk, and runs each session in its own folder with up to 12 kept.
- **`blackbox.h` + `session.py`** — an mmap'd flight recorder written from inside the game: per-frame timings, inputs, focus, managed/engine events, stalls over 30 ms with stacks, saves, memory, GPU busy, whole-chip GPU/CPU/DRAM watts from IOReport's Energy Model, command-buffer timeline (opt-in) and a flicker detector. `session.py` reads a `box.bin` even after a crash or kill.
- **`input.h`** — raw mouse without acceleration or coalescing, matching Windows raw input.
- **Local Steam backend** — the lifted `steam_api64` is replaced with an offline, read-only implementation, so no Steam client, account or network is required.

More detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). The two Spanish working dossiers in [docs/](docs/) are historical snapshots (2026-12-18 and 2026-12-19) with the full measurements, dead ends and open questions.

## Repository map

| Path | What it is |
|---|---|
| `native/macplayer/` | Mac player: IL2CPP bridge, `Startup.dylib` sources, launcher, Python build/session tools, installer. |
| `native/shaders/` | DXBC → Metal translation (`macmetal.py`), incremental game-update conversion (`update.py`), census/probe/extract research tools. |
| `native/burst/` | Lifts the game's Burst library to an ARM64 bundle, with its own runtime shim (`rt.c`) and dispatch resolver. |
| `native/tools/` | Reusable reverse-engineering toolkit: the x86-64 → C lifter (`lift.py`), IL2CPP method/field dump (`methods.py`, `gamedis.py`, `callers.py`), symbol recovery from Unity's PDB server (`pdbsym.py`, `crtfind.py`), byte-pattern address lookup across game builds (`guestaddr.py`), encrypted metadata extraction, and the off-screen lab (`drive.m`, `gpulab.m`, `probe.m`, `sim.m`, `passbench.m`, `socpower.c`). |
| `native/build.sh`, `native/play.sh`, `native/relink.py`, `native/testrun.sh` | DAISY standalone route: full lift, runtime relink, muted benchmark runs. |
| `native/patches/` | Patches against DAISY v1.3 (`ad7f83d`); PolyForm Noncommercial, see [native/patches/README.md](native/patches/README.md). |
| `armhost/`, `steam/`, `packaging/` | Wine ARM64 + FEX + DXMT route and its Steam bridge, app packaging and benchmark tools. |
| `docs/` | Architecture notes, screenshots, historical dossiers. |

## Building the Mac player from scratch

Requirements: an Apple Silicon Mac on macOS 14+, Xcode command-line tools, Homebrew `llvm` and `uv`, Python 3 with `pefile` and `capstone`, about 6 GB of free disk for the lifted objects, and the better part of an hour for the lift. The numbers below are for the tested combination; other Unity 6 builds and other games will need changes (see the next section).

**0. Your own game files**, unmodified, in `game/` (ignored by git):

```text
game/Quadrillion_Carrots.exe
game/UnityPlayer.dll
game/GameAssembly.dll
game/baselib.dll
game/Quadrillion_Carrots_Data/
game/steamapps/appmanifest_5152560.acf
```

For the tested build `27552034`, MD5 checksums:

| File | MD5 |
|---|---|
| `GameAssembly.dll` | `e85570279e8aae4462027f0f9b3b9d2d` |
| `UnityPlayer.dll` | `2a6d767b8437c5bbfbc170757ec6064c` |
| `baselib.dll` | `87429a5aac9f2dd195b84bebd91ec7c1` |
| `Quadrillion_Carrots.exe` | `0d0bda2ee784b5196365510718420f65` |

**1. Tools.**

```sh
python3 -m pip install pefile capstone
brew install llvm uv
mkdir -p build/shaders
uv venv build/shaders/venv
uv pip install --python build/shaders/venv/bin/python UnityPy==1.25.4 pefile capstone
```

**2. The official Unity player.** Get the Unity 6000.6.11f1 (changeset `34837772f4f8`) macOS ARM64 player with IL2CPP support from Unity and place it at `build/unity-mac/macos_arm64_player_nondevelopment_il2cpp/UnityPlayer.app`.

**3. DAISY v1.3 with the port patch.**

```sh
git clone https://github.com/nullmoth/daisy build/daisy-src
git -C build/daisy-src checkout ad7f83d
git -C build/daisy-src apply ../../native/patches/daisy-v1.3-carrots.diff
```

**4. Symbols, then lift.** `symbols.sh` reads the PDB id from your `UnityPlayer.dll`, fetches Unity's public symbols, and finds the runtime's copies of C library functions. `build.sh` with `DAISY_SRC_ONLY=1` stops after lifting `GameAssembly`/`baselib` to C and ARM64 objects, which is all the Mac player needs (omit `DAISY_SRC_ONLY=1` to also link the DAISY standalone app).

```sh
native/symbols.sh
DAISY_OMIT=unityplayer.dll DAISY_SRC_ONLY=1 native/build.sh
```

**5. Convert the shaders to Metal** (writes `build/macshaders/merged` and `convert-report.json`):

```sh
mkdir -p build/macshaders
(cd build/macshaders && ../shaders/venv/bin/python -I \
  ../../native/shaders/macmetal.py convert ../../game/Quadrillion_Carrots_Data merged)
```

An earlier DAISY standalone run leaves the D3D11 shaders it actually bound in `native/build/daisy/learn`; pass `--used ../../native/build/daisy/learn` to `convert` to use the same slot assignment the original runtime learned. It is optional on a first build.

**6. First link.** This creates `build/macplayer`, clones the Unity player, applies the converted shaders, links `GameAssembly.dylib` once, runs the game's own IL2CPP to dump internal-call signatures (`signatures.inc`), and links again with the typed bridge. `--urp` keeps URP (the route the installed app uses); without it the built-in pipeline is requested.

```sh
python3 native/macplayer/build.py --urp
```

**7. Burst and lab metadata.** `methods.py` asks the linked IL2CPP for every method name and address (`methods.txt`, `fields.txt`); `burstlib.py` lifts `lib_burst_generated.dll` with the SSE2 variant and the engine names from that table.

```sh
bash native/macplayer/abi.sh ../tools/methods.py
python3 native/burst/burstlib.py
python3 native/macplayer/build.py --urp     # picks up build/burst/lib_burst_generated.bundle
```

**8. Install and play.** `native/mac.sh` installs the self-contained app to `native/build/mac/Quadrillion Carrots.app` (own save folder under `native/build/mac/home`, offline Steam backend, sessions recorded in `native/build/mac/sessions/`) and opens it. If your game is currently installed at `~/Library/Application Support/QuadrillionCarrots-Mac/` by an older `install.sh`, update it with `native/macplayer/install.sh`, which refuses while the game is open and backs up the save and previous app first; `native/macplayer/install.sh --check` compares the installed build without touching it.

```sh
native/mac.sh              # install and open
native/mac.sh --open       # open what is already installed
native/macplayer/session.py # summarize the newest session
```

## Retargeting to another game or build

This is a working toolkit, not a one-click recompiler for arbitrary games. The parts that transfer are mechanisms, and they are the reason it is published:

1. **Lift only the managed game code; keep the official Unity player.** Game logic (`GameAssembly.dll`, IL2CPP C++) and Burst jobs are what get lifted. Unity's own ARM64 runtime does Metal, audio, scene loading and UI. That avoids reimplementing an engine and keeps the hot path native.
2. **Bridge by real signatures.** `native/macplayer/abi.py` reads every `il2cpp` internal call from the game's metadata (argument widths, float registers, stack arguments, bool cleanup). `signatures.py` turns that into typed ARM64 callbacks. Hard-coded register-level glue breaks silently; this table is generated per game.
3. **Translate shaders offline from the game's own serialized bindings.** `native/shaders/macmetal.py` turns D3D11 bytecode into Metal source with the constant-buffer layouts, texture/sampler slots, subpass remaps and compute threadgroup sizes Unity already serialized. `native/shaders/update.py` reuses converted shaders when their bytes did not change between game builds (72 of 72 produced identical output).
4. **Make addresses survive updates and keep names honest.** `native/tools/guestaddr.py` locates functions by byte patterns with exactly-one-match checks instead of absolute addresses. Obfuscated method names change every build (`MenuScreen::dgp` in 27552034, `ddx` in 27417433): `methods.py` dumps every current name and address, and the lab's `drive.m` reports a missing method instead of crashing when its hard-coded name is gone.
5. **Cache what costs hitches.** Pipelines and compiled shader libraries are keyed by source hash / descriptor and serialized into Metal binary archives; anything not seen before is learned during play and kept in Application Support.
6. **Measure with an in-process recorder.** `blackbox.h` is an mmap'd, crash-safe session recorder; `session.py` reconstructs FPS percentiles, GPU time, CPU time, stalls with symbols, power and memory. The off-screen lab (`native/air.sh`, `native/tools/drive.m`, `gpulab.m`) drives the game and ablates render passes with no display attached.

What is game- or build-specific and must change for another target: the module list and bridge assumptions (`build.py`, `bridge.c`), the `virtual` functions replaced in `Startup.dylib`, the byte patterns in `guestaddr.py` and the Burst CPU-level probe, the scene indices and method names in `native/tools/scripts/`, the shader translator version assumptions, and the module/symbol layout in `native/build.sh`. `native/air.sh` and `native/tools/airsync.sh` assume a second Mac reachable as `ssh air` with the repo at `~/RE-CARROTS`; edit the host or use `native/macplayer/run.sh` on a single machine.

## Updating to a new game build

The full checklist lives in [native/macplayer/README.md](native/macplayer/README.md). In short: lift the new `GameAssembly.dll` and `baselib.dll`, re-run `macmetal.py` (or `update.py` to copy unchanged shaders from the previous converted data), rebuild Burst and the Mac player, refresh method names with `abi.sh ../tools/methods.py`, and update the obfuscated method names the lab needs. Version-independent addresses come from `guestaddr.py`; it stops if a pattern does not match exactly once.

## License and notice

The original code in this repository is MIT licensed; see [LICENSE](LICENSE). It does not include any part of Quadrillion Carrots; the game's binaries and data belong to their respective owners and you need your own copy to build or play.

`native/patches/daisy-v1.3-carrots.diff` is a derived work of [DAISY](https://github.com/nullmoth/daisy) and is distributed under its license, **PolyForm Noncommercial 1.0.0** (Required Notice: Copyright (c) 2026 NullMoth Systems), not MIT. DAISY, Wine, FEX, DXMT, NotProton, Unity, HLSLcc, UnityPy, Capstone and pefile are not bundled; see [NOTICE.md](NOTICE.md) for the component and license table. Review the DAISY terms before redistributing any binary you build from it.
