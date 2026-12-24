# Architecture

This is the short tour of the Mac player (the active route). For raw measurements and the history of how each piece was found, read the two Spanish dossiers in this folder; they are snapshots from 2026-12-18 and 2026-12-19 and some details changed since.

## Boot sequence

```text
Quadrillion Carrots.app/Contents/MacOS/Carrots        (native/macplayer/launch.c)
  sets HOME / CFFIXED_USER_HOME / W64_ROOT to the app's own folders
  UNITY_USE_METAL_DISPLAY_LINK=1 (Steam calls are answered in-process; no Steam client or account)
  redirects stdout/stderr through a child process into sessions/<date>/Player.log
  caps the logical window to 1920x1080, sets DYLD_INSERT_LIBRARIES=Startup.dylib
  execs UnityPlayer -force-metal -screen-fullscreen 1 ...
    │
UnityPlayer.app/Contents/MacOS/UnityPlayer             (official Unity 6000.6.11f1 ARM64)
  ├─ Frameworks/UnityPlayer.dylib                      engine, Metal, URP, audio
  ├─ Frameworks/GameAssembly.dylib                     lifted IL2CPP + w64 runtime + bridge + unwind
  ├─ PlugIns/lib_burst_generated.bundle                lifted Burst library (SSE2 variant)
  ├─ Frameworks/Startup.dylib                          hooks installed before main
  └─ Resources/Data                                    cloned game data with Metal shaders
        │
Startup.dylib (native/macplayer/bootstrap.m + headers)
  interposes NSApplicationMain, creates Unity's NSApplication/delegate
  box_install()        mmap session recorder (blackbox.h)
  input_install()      raw mouse: no acceleration, no coalescing (input.h)
  shaders_install()    library cache + MTLBinaryArchive learning (shadercache.h)
  metalopt_install()   depth-only shadow PSOs, private targets, far-cascade cache (metalopt.h)
  glass_install()      renders into own textures, presents when the GPU finishes (glass.h)
  pacing_install()     queue/latency measurement (pacing.h; passive under glass)
  vquery_install()     VirtualQuery for the collector's stack walk (vquery.h)
  gcboot.h             keeps incremental GC off until the menu
```

At start Unity loads the module table from `build.py`: the original Windows `GameAssembly.dll`, `baselib.dll`, `steam_api64.dll` and the executable image are represented by the lifted ARM64 image; 18 missing imports of `GameAssembly.dll` are answered with stubs. `Player.log` shows the engine version (`6000.6.11f1`, changeset `34837772f4f8`), `Forcing GfxDevice: Metal`, the selected High preset, `steam: offline backend (no Steam client)`, and `Warmup stalled at 0/714 variants. Continuing startup.` — Unity's own pipeline warm-up does nothing here; the shader cache covers the cost instead.

The game's menu is scene 2 and the world is scene 3 (`loaded= 0 1 2` → `loaded= 0 1 3`). Every session keeps its own folder `<app>/sessions/<date>/` with `Player.log` and `box.bin`; the last 12 are kept.

## The lifted code layer

- **Image lift.** `native/build.sh` runs DAISY's `tools/daisy64.py` with `native/patches/daisy-v1.3-carrots.diff` applied. It rewrites the x86-64 PE images to C, compiles them to ARM64 objects under `build/daisy-src/build/app_Carrots/pre/`, and (for the Mac player) stops at the objects with `DAISY_SRC_ONLY=1 DAISY_OMIT=unityplayer.dll`, because `UnityPlayer` itself is the official macOS build.
- **Guest address space.** The lifted code runs with identity pointers: guest addresses are host addresses; `GameAssembly.dll` lives at a fixed base (`0x10011000000`, see `native/tools/guestaddr.py`). `vquery.h` intercepts the lifted image's `VirtualQuery` for the Unity/iOS collector stack walk and returns whole mappings plus the concrete `AllocationBase`; calls at start drop from 1,063,051 to 245.
- **`GameAssembly.dylib`.** `native/macplayer/build.py` compiles `bridge.c`, `unwind.cpp`, the lifted `a64glue`/module objects and links them against the lifted `w64` runtime. The first link has no signature table; `abi.py` loads the dylib, calls `il2cpp_init`, and walks every class/method/parameter. `signatures.py` emits typed callbacks only for the calls where Windows x64 and AAPCS64 disagree: floats/doubles, narrow integers, more than eight arguments, struct shapes. The second link includes `signatures.inc`. The table is rebuilt whenever `abi.py` or `signatures.py` changes.
- **`bridge.c`.** Every `il2cpp_*` export is routed to `base + rva` in the lifted image. Unity's callbacks into game code go through `cb*` entries; bools and bytes are cleaned above their width before a call and results are written back in the right register class. `unwind.cpp` turns a managed exception into a C++ `Managed` object caught at the bridge's `guarded_call`, never unwinding through ARM64 engine frames.
- **Burst.** `native/burst/burstlib.py` uses `native/tools/lift.py` (Capstone → C) to lift every function of `Quadrillion_Carrots_Data/Plugins/x86_64/lib_burst_generated.dll` to `lib_burst_generated.bundle`. Its entry points are exported by method hash; engine functions are resolved by icall name with signatures from `methods.txt`; `GetAsyncCompiledAsyncDelegateMethod` returns 0 so managed calls stay in IL2CPP. The CPU-level probe answers SSE2 (`native/tools/guestaddr.py`).
- **Steam.** The lifted runtime answers the game's Steam API calls itself (`w64/steam64.m` in the DAISY patch) and always takes that path (`st_load()` in `w64/steamcore.h`). The `SteamClient` interfaces are in-process mock objects with fixed local answers for ownership, user id, stats and achievements. There is no Steam client, account, sign-in, license check, appmanifest or network; saves live in the player's own `home` folder.

## Shaders and data

`native/macplayer/build.py` clones the official player's data folder and the game's `Quadrillion_Carrots_Data` into `build/macplayer/UnityPlayer.app/Contents/Resources/Data`, then:

1. `metal.py` selects Metal in `globalgamemanagers` (API 16), points URP references at the original values with `--urp`, and rewrites `boot.config` (`gfx-enable-gfx-jobs=0`, `gfx-threading-mode=2`; split graphics jobs bus-errors in `ConstantBuffersMetal::PrepareConstantBuffer`).
2. Copies the files from `build/macshaders/merged` — the output of `native/shaders/macmetal.py convert`, which cloned the game data and added Metal (platform 14) programs to every `Shader` and `ComputeShader` using the game's serialized parameter blocks. The engine's own `Resources/unity default resources` stays the official macOS one.
3. `picture.py data 100 linear` sets the High preset to 100% render scale and linear upscale (the game ships linear since build 27552034).
4. `shadowmap.py data 1024` sets the main shadow map to 1024 (4096 cost 18.8 ms in the lab's foliage view; 1024 cost ~1/255 average image difference).

The game keeps using the serialized Unity objects; nothing is re-authored by hand.

## Shader and pipeline caches

`shadercache.h` replaces four Metal entry points on the device class:

- **Shader libraries.** `newLibraryWithSource:options:error:` hashes source + compile options (SHA-256) and looks the key up in `libraries.bin` inside the bundle (read-only baseline) and in `libraries.user.bin` under `~/Library/Application Support/QuadrillionCarrots-Mac/Shaders/`. A miss compiles normally and, unless `MAC_SHADERS_FROZEN=1`, appends the serialized library to the user file. Older builds stored libraries in the bundle; they keep working.
- **Render pipelines.** `newRenderPipelineStateWithDescriptor:error:` first asks the combined `MTLBinaryArchive` list (the bundle's `pipelines.bin` plus learned buckets) with `MTLPipelineOptionFailOnBinaryArchiveMiss`. A hit is returned immediately; a miss compiles without the archive, learns the descriptor in the background, deduplicates by descriptor hash, and packs several descriptors per archive bucket file. A bucket that the archiver refuses is split by bisection; a single bad descriptor is dropped and counted (`refused`). An idle flush commits pending descriptors after two quiet ticks.
- **Compute pipelines.** The same fail-on-miss / learn path for `MTLComputePipelineDescriptor`.
- **Timing.** Anything that takes more than 20 ms is logged (`macplayer: ... took N ms`), and `macplayer: shaders ready ...` summarizes hit/miss counts at exit. `MAC_NOSHADERCACHE=1` bypasses the caches, `MAC_STATS=1` prints periodic counters.

The caches live in Application Support so replacing the app does not wipe what was learned. `native/macplayer/session.py` and the logs in `sessions/` show how many pipelines were found, made and refused per run.

## Metal optimizations

`metalopt.h` only touches descriptors that match audited patterns:

- **Depth-only shadow PSOs.** If a pipeline has no color attachment and has depth/stencil, and its vertex function is one of the audited shadow shaders (SHA-256), the fragment function is dropped. This is the largest single GPU saving on the foliage view (see the dossier).
- **Far-cascade companion PSOs.** For alpha-tested shadow shaders (`zfar` mask, cascades 2 and 3 by default), the first PSO gets a companion depth-only variant. When the cascade is outside the mask, the companion replaces the original for that draw. Companions are built on a utility queue and cached by key so the render thread never blocks on a second compile.
- **Private render targets, memoryless depth/stencil, store-action cleanup** are interposed where their composite effect was verified, with fallbacks to the original call counted in the exit stats (`macplayer: metalopt ...`).

The optimizer counts every substitution; `MAC_STATS=1` logs the totals. `MAC_NOMETALOPT=1` disables it, and `MAC_NOZFAR=1`, `MAC_NOMEMORYLESS=1`, `MAC_NOPRIVATERT=1` turn off one piece at a time when bisecting a rendering regression.

## Presentation

`glass.h` intercepts `CAMetalDisplayLink`/`CAMetalLayer` presentation. Unity renders into one of four textures owned by the port. When the frame's command buffer completes, `glass` copies it into the real layer's drawable and presents it `atTime:d.target`. No finished frame is discarded under glass; if the GPU finishes late, the previous frame stays one more refresh (this removed a class of dropped frames and took the 2026-12-17 Air lab from 40 to 60 fps). `pacing.h` measures queue depth and intended frame times and is passive while glass is on. `drive.m` (`DRIVE_REAL`) can drive the shipped glass path off screen.

## Recorder and off-screen lab

`blackbox.h` writes a fixed-layout mmap file (`box.bin`) designed to survive a crash or `kill -9`: a header with wall/up time, pid and Unity image base, a 262,144-frame ring (64 bytes each: start, target, shown, main ms, GPU ms, GPU end, frame number, flags, mouse deltas, main CPU), and a 65,536-event ring (keys, mouse, wheel, focus, engine events, stalls >30 ms with an ARM64 stack, saves, memory, IOAccelerator GPU busy, IOReport whole-chip GPU/CPU/DRAM watts, command-buffer timeline when `MAC_CBTRACE=1`, flicker detector when enabled). Exit hooks run through `exit()` and `_exit()` interposition so the recorder and shader caches commit on both quit paths. `session.py` reads `box.bin` and prints fps/percentiles, stalls and stacks (via `atos` when the matching build is present), power, memory and errors from `Player.log`.

The off-screen lab (`native/air.sh`) copies the built player to a second Mac (`ssh air`), runs it in the background graphics session with `drive.dylib` and optional `gpulab.dylib`, `probe.dylib` or `sim.dylib` injected, and syncs the results back to `build/testruns/air/<label>/`. `drive.m` reads a script (`native/tools/scripts/*.txt`), takes screenshots, drives inputs and can call game methods; `gpulab.m` reports Metal passes, GPU time per pass, ablations (`ablate`), pipeline sweeps (`sweep`), `alt` variant swaps and `zfar` cascade swaps. Nothing in the lab touches the real save in `~/Library/Application Support/...`.

Development used two Macs: the main Mac mini (`Mac16,10`), kept for playing (native/macplayer/run.sh refuses to start tests there unless `OWNER_ASKED=1`), and a MacBook Air that ran the off-screen lab.

## Version portability

- Addresses that depend on the build are found by byte patterns in `native/tools/guestaddr.py` (`GC_get_stack_min`, Burst's CPU level); a missing or duplicate match stops the build.
- `native/macplayer/gcboot.h` keeps IL2CPP's incremental collector off until the menu because build 27552034 frees live objects while starting; 7 of 7 starts fail without it, and with `GC_DISABLE_INCREMENTAL=1` or a slowed first stack walk they succeed. The root cause is unknown.
- Obfuscated method names change with every game update (`MenuScreen::dgp` in 27552034, `ddx` in 27417433). `native/tools/drive.m` calls the current name for "Continue" and reports a missing method instead of crashing; after updating, re-run `bash native/macplayer/abi.sh ../tools/methods.py` and use `gamedis.py` to find the new name. It is the parameterless method that calls `StartGameAsync` with mode 0 and does nothing without a save.
- Shader conversion output is deterministic: a shader with identical bytes gives identical output (72 of 72 compared between 27417433 and 27552034), which is what `native/shaders/update.py` relies on.
- The lifted object files in `build/daisy-src/build/app_Carrots/pre/` are reused by name across builds; delete that folder after changing the lifter.
