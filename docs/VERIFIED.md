# Verification record — 2026-12-24

Test machine: Mac mini (`Mac16,10`), Apple M4, 10 cores, 16 GB unified memory, macOS 26.3 (Darwin 25.3.0), 48 GB free on the build volume. Game files: Quadrillion Carrots build `27552034`, MD5s as in the root README. No Steam process was running or installed during any of these runs.

## 1. Fresh clone on Apple Silicon

<!-- CLEAN-CLONE -->

## 2. Linux ARM64 (generic ARM host)

Ubuntu 24.04 (noble) cloud image `ubuntu-24.04-server-cloudimg-arm64`, kernel `aarch64`, 4 vCPU, 4 GiB RAM, running under Lima 2.2.1 (`vz`) on the same M4. Ubuntu clang 18.1.3, Python 3.12.3. venv from PyPI: `UnityPy==1.25.4 pefile capstone lz4`. Repository cloned from GitHub inside the guest; only two small inputs were copied in: `Quadrillion_Carrots_Data/globalgamemanagers.assets` (2,596,360 B) and `Quadrillion_Carrots_Data/Plugins/x86_64/lib_burst_generated.dll` (1,768,960 B).

### 2.1 Shader translation (DXBC → Metal MSL) is byte-identical on Linux ARM64

```sh
# guest: ~/work, data/ contains only globalgamemanagers.assets
./venv/bin/python -I repo/native/shaders/macmetal.py convert data out
```

Guest output:

```text
globalgamemanagers.assets 51 {'d3d11 vs': 1304, 'metal vs': 1304, 'd3d11 ps': 4061, 'metal ps': 4060, 'failed ps': 1, 'd3d11 cs': 59, 'metal cs': 59}
{"u1 in texture": 1}
e2054b4cb382927cd9cfa0de4eb7822aa8110e54e2c59feff470d5259ad16990  out/globalgamemanagers.assets
```

macOS host reference for the same input, serial (`--jobs 1`) and parallel (`--jobs 4`), and the clean-clone build's `merged/globalgamemanagers.assets`: all SHA-256 `e2054b4cb382927cd9cfa0de4eb7822aa8110e54e2c59feff470d5259ad16990`.

### 2.2 x86-64 → C lifter runs on Linux ARM64 and emits AArch64-compilable C

```sh
# guest: ~/work
./venv/bin/python repo/native/tools/lift.py lib_burst_generated.dll lifted.c 1000 15d0 1620 1630 3410 4010
clang -O2 -fPIC -I repo/native -w -c lifted.c -o lifted.o
file lifted.o; readelf -h lifted.o | grep -E 'Machine|Class'; nm lifted.o | grep ' T F_' | head -8
```

Guest output:

```text
2 functions lifted, 4 traps -> lifted.c
lifted.o: ELF 64-bit LSB relocatable, ARM aarch64, version 1 (SYSV), not stripped
  Class:                             ELF64
  Machine:                           AArch64
00000000000003ec T F_1000
0000000000000000 T F_15d0
0000000000000340 T F_1620
00000000000003f4 T F_1630
00000000000003fc T F_3410
0000000000000404 T F_4010
```

The generated `lifted.c` has SHA-256 `67a06fbb86993cb38588be2bced878b0ad3a456019865d3cf7d7e49c58fe0cc9` on both the Linux ARM64 guest (Python 3.12) and the macOS host (Python 3.14). On the host, the full CLI run over `lib_burst_generated.dll` lifts 2,109 functions with 382 trap stubs (`native/burst/burstlib.py` adds address-taken leaves and the engine-name resolver used by the game).

### 2.3 What this does and does not prove

- Proved: the pure-Python parts of the toolkit (DXBC → Metal translation with UnityPy/lz4, and the x86-64 → C lifter with Capstone/pefile) run on ARM64 Linux and produce identical artifacts; the lifted C compiles for AArch64 ELF.
- Not provided or tested: a playable non-macOS build. The Mac player links the official Unity 6000.6.11f1 macOS ARM64 player (`UnityPlayer.app` from Unity's `MacEditorTargetInstaller` package) and injects a Mach-O `Startup.dylib`; those are macOS/Apple specifics. Unity's release feed for 6000.6.11f1 lists a macOS ARM64 editor/player and a Windows ARM64 editor, and no Linux ARM64 desktop player. A Windows-on-ARM, Linux ARM64 or Android target would need its own Unity runtime/player, ABI bridge and graphics translation layer.
