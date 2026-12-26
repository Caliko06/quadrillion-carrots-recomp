# Notice

This repository contains source code, build scripts and notes for **Quadrillion
Carrots — Apple Silicon recomp**, a native ARM64 recompilation of Quadrillion
Carrots.

## What the release is

The GitHub Release artifact `QuadrillionCarrots-macOS-arm64.dmg` is this
project's own recompiled build. It packages its own runtime and data inside the
app so that a user can download it, install it, and play 100% offline. It does
not require Steam, a Steam client, a Steam account, an appmanifest, or any Steam
files. The app does not ask for, read, copy, or depend on any separate game
folder or copy of the game. Nothing is downloaded at play time.

The git repository contains source and build scripts, not game binaries. To
rebuild from source you provide the input files in `game/` (ignored by git),
following the instructions in the README.

## No Steam

Nothing here needs Steam: no Steam client, account, sign-in, license check,
appmanifest or network. The lifted runtime answers the game's Steam API calls
in-process with its own local implementation (`w64/steam64.m` in the DAISY
patch): ownership, user id, stats and achievements are fixed local answers, and
no Steam library is loaded or called. No Steam component is bundled in the
release.

## Responsibility and disclaimer

This project is provided as-is, without warranty of any kind. You are solely
responsible for your own decisions and actions when downloading, installing, or
using it. The LLM used during development is a tool, not an author, co-author,
legal representative, or spokesperson for this project. Nothing here modifies
any legal obligations applicable to the provider.

## License

The original source code in this repository is released under the MIT License;
see [LICENSE](LICENSE).

`native/patches/daisy-v1.3-carrots.diff` is a change/new work based on
[DAISY](https://github.com/nullmoth/daisy) v1.3 and contains context from its
source. It is distributed under the **PolyForm Noncommercial License 1.0.0**
(the DAISY license), not MIT. Required Notice: Copyright (c) 2026 NullMoth
Systems (https://nullmothsystems.com). See `native/patches/README.md`. The
release app contains lifted code derived from DAISY and is distributed under
these same noncommercial terms. Review the DAISY terms before redistributing
the release app or any binary you build from it.

## Components in the prebuilt release app

| Component | Role in the app | Terms |
|---|---|---|
| Quadrillion Carrots recompiled build and data | Runtime and data packaged inside the release app; not committed to git | Distributed as part of this project's release build |
| Lifted runtime derived from [DAISY](https://github.com/nullmoth/daisy) v1.3 (`ad7f83d`) | Lifted code and the in-process Steam layer | PolyForm Noncommercial 1.0.0; Required Notice: Copyright (c) 2026 NullMoth Systems (https://nullmothsystems.com) |
| [Unity](https://unity.com) 6000.6.11f1 macOS ARM64 player | Official Unity ARM64 runtime inside the app bundle | Unity's own terms |

## Components fetched or expected at build time (not bundled as source)

| Component | Used for | License (upstream) |
|---|---|---|
| [DAISY](https://github.com/nullmoth/daisy) v1.3 (`ad7f83d`) | x86-64 PE lifter/runtime base for lifted code; DXBC translator | PolyForm Noncommercial 1.0.0 |
| [Unity](https://unity.com) 6000.6.11f1 macOS ARM64 player | Official Unity ARM64 `UnityPlayer.app`, fetched from Unity's public CDN by `native/tools/get_unity_player.sh`; bundled in the release app | Unity's own terms |
| [UnityPy](https://github.com/K0lb3/UnityPy) 1.25.4 | Reading and rewriting Unity serialized assets for shader conversion | MIT |
| [Capstone](https://www.capstone-engine.org/) / [pefile](https://github.com/erocarrera/pefile) / [lz4](https://github.com/python-lz4/python-lz4) | Disassembly, PE parsing and shader-blob decompression | BSD-3-Clause / MIT / BSD-3-Clause |
| [HLSLcc](https://github.com/Unity-Technologies/HLSLcc) | Optional old DXBC research probe in `native/shaders` (not needed for the Mac player build) | see upstream |
| `uv`, LLVM, clang | Build tooling (installed via Homebrew / Xcode command-line tools) | MIT / Apache-2.0 with LLVM exception |
