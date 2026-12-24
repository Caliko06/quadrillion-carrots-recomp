# Notice

This repository contains source code, build scripts and notes for a native Apple
Silicon recompilation of **Quadrillion Carrots**. It does **not** contain the
game: no executables, DLLs, managed assemblies, assets, shaders, audio, saves or
Steam files from the game are distributed here. Quadrillion Carrots is the
property of its authors and publisher (OWN IT SOLUTIONS); you need your own
legally obtained copy to build or play this port.

## License

The original code in this repository is released under the MIT License; see
[LICENSE](LICENSE).

Exceptions and third-party components:

- **`native/patches/daisy-v1.3-carrots.diff`** is a patch against
  [DAISY](https://github.com/nullmoth/daisy) v1.3 and contains context from its
  source. It is a changed/new work of DAISY and is distributed under the
  **PolyForm Noncommercial License 1.0.0** (the DAISY license), not MIT.
  Required Notice: Copyright (c) 2026 NullMoth Systems (https://nullmothsystems.com).
  See `native/patches/README.md`.
- The repository does not bundle DAISY, Wine, FEX, DXMT, NotProton, Unity,
  HLSLcc, UnityPy, Capstone or pefile. Scripts download or expect them
  separately, and each keeps its own license. See the component table below.

| Component | Used for | License (upstream) |
|---|---|---|
| [DAISY](https://github.com/nullmoth/daisy) v1.3 | x86-64 PE lifter/runtime base for the lifted `GameAssembly`/`baselib` and for `pe2mac/dxbc.py` | PolyForm Noncommercial 1.0.0 |
| [Wine for Apple Silicon](https://github.com/Irz-Z/wine-macos-native) | Wine route host | LGPL-2.1-or-later |
| [FEX](https://github.com/FEX-Emu/FEX) | x86-64-on-ARM64 translation in the Wine route | MIT |
| [DXMT](https://github.com/3Shain/dxmt) | Direct3D 11 to Metal in the Wine route | LGPL-2.1-or-later |
| [NotProton](https://github.com/jhthorp/notproton) | Wine/DXMT glue referenced by the Wine route | GPL-3.0 |
| [Unity](https://unity.com) 6000.6.11f1 | Official macOS ARM64 Unity player (obtained by you from Unity) | Unity's own terms |
| [HLSLcc](https://github.com/Unity-Technologies/HLSLcc) | Offline DXBC translation experiments in `native/shaders` | see upstream |
| [UnityPy](https://github.com/K0lb3/UnityPy) | Reading/rewriting Unity serialized assets for shader conversion | MIT |
| [Capstone](https://www.capstone-engine.org) / [pefile](https://github.com/erocarrera/pefile) | Disassembly and PE parsing in the lifter and tools | BSD-3-Clause / MIT |

If you build the DAISY standalone app or the Mac player, the DAISY license terms
(including its noncommercial restriction and notice requirement) apply to the
DAISY-derived parts you build or redistribute; review them before sharing
binaries.
