# Notice

This repository contains source code, build scripts and notes for a native ARM64
recompilation of **Quadrillion Carrots**. It does **not** contain the game: no
executables, DLLs, managed assemblies, assets, shaders, audio or saves are
distributed here. The game's files belong to their respective owners; put the
game's Windows files in `game/` to build.

## No Steam

Nothing here needs Steam: no Steam client, account, sign-in, license check,
appmanifest or network. The lifted runtime answers the game's Steam API calls
in-process with its own local implementation (`w64/steam64.m` in the DAISY
patch): ownership, user id, stats and achievements are fixed local answers, and
no Steam library is loaded or called.

## License

The original code in this repository is released under the MIT License; see
[LICENSE](LICENSE).

`native/patches/daisy-v1.3-carrots.diff` is a change/new work based on
[DAISY](https://github.com/nullmoth/daisy) v1.3 and contains context from its
source. It is distributed under the **PolyForm Noncommercial License 1.0.0**
(the DAISY license), not MIT. Required Notice: Copyright (c) 2026 NullMoth
Systems (https://nullmothsystems.com). See `native/patches/README.md`. Review
the DAISY terms before redistributing any binary you build from it.

## Components fetched or expected at build time (not bundled)

| Component | Used for | License (upstream) |
|---|---|---|
| [DAISY](https://github.com/nullmoth/daisy) v1.3 (`ad7f83d`) | x86-64 PE lifter/runtime base for lifted `GameAssembly`/`baselib`; DXBC translator | PolyForm Noncommercial 1.0.0 |
| [Unity](https://unity.com) 6000.6.11f1 macOS ARM64 player | Official Unity ARM64 `UnityPlayer.app`, fetched from Unity's public CDN by `native/tools/get_unity_player.sh` | Unity's own terms |
| [UnityPy](https://github.com/K0lb3/UnityPy) 1.25.4 | Reading and rewriting Unity serialized assets for shader conversion | MIT |
| [Capstone](https://www.capstone-engine.org) / [pefile](https://github.com/erocarrera/pefile) / [lz4](https://github.com/python-lz4/python-lz4) | Disassembly, PE parsing and shader-blob decompression | BSD-3-Clause / MIT / BSD-3-Clause |
| [HLSLcc](https://github.com/Unity-Technologies/HLSLcc) | Optional old DXBC research probe in `native/shaders` (not needed for the Mac player build) | see upstream |
| `uv`, LLVM, clang | Build tooling (installed via Homebrew / Xcode command-line tools) | MIT / Apache-2.0 with LLVM exception |
