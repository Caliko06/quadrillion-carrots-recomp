# Quadrillion Carrots shaders on macOS

The game ships Direct3D 11 / DXBC programs for Windows. The Mac player needs Metal
(platform 14) programs inside Unity's serialized `Shader` and `ComputeShader`
objects. This folder contains the tools that census, probe, translate and update
those shaders, and `macmetal.py` is the path the Mac player actually uses.

## Current pipeline: `macmetal.py`

`native/macplayer/build.py` consumes the output of:

```sh
mkdir -p build/macshaders
build/shaders/venv/bin/python -I native/shaders/macmetal.py convert \
  game/Quadrillion_Carrots_Data build/macshaders/merged --jobs 8 \
  [--used native/build/daisy/learn]
```

`--jobs N` translates the D3D11 programs of each `Shader` in N worker processes
(and `ComputeShader` objects in the parent); the default is 1. Output is applied
in the original order, so it is byte-identical to the serial run (`--jobs 4` on
`globalgamemanagers.assets` gives the same SHA-256) and one huge Shader asset
uses every core instead of stalling one.

Prerequisites: the UnityPy venv from the root README (`UnityPy==1.25.4`), and
DAISY v1.3 patched in `build/daisy-src` (`macmetal.py` imports
`pe2mac/dxbc.py` for the DXBC → MSL translation). The output folder must be
`build/macshaders/merged` for `build.py`; the report goes to
`build/macshaders/convert-report.json`.

How it fits the official player (Unity 6000.6.11f1, names from Unity's dSYM):

- `CreateMetalShaderShaderLab 0xc31434` reads the payload header;
  `CreateFromShaderLabSource 0xc2f8fc` compiles the source (or a metallib with
  flag `0x100`) and copies `GpuProgramParameters` from the serialized parameter
  blocks (`0xc2faa4`). Resources bind by serialized slots, not by reflection.
- `CreateRenderPipeline 0xc32b20` matches vertex channels to the function's
  `vertexAttributes` by index; official channels use target 13 + attribute index.
- `GetShaderGenerateFunctionConstants 0xc3061c` sets function constant 0 to the
  subpass input remap and 1 to the color output remap (one nibble per target).
- Constant buffers stay raw `uint4` arrays, so their layout is the D3D11 layout
  the serialized parameter blocks describe. Slots: constant buffers → `buffer(0..)`
  without holes, texture `tN` → `texture(N)`, sampler `sN` → `sampler(N)` or an
  inline `constexpr sampler`, buffers (`t`/`u`) → slots after the constant buffers.
  The vertex entry point gets `[[position, invariant]]` so clip-space position is
  not fused differently from D3D.

Result of the 2026-12-16 conversion over the eight files with shaders: **7,534 of
7,534 vertex**, **46,361 of 46,363 pixel** and **59 of 59 compute** programs
converted. The two pixel failures are `sampleinfo` and `u1 in texture`.
"Converted" does not mean pixel-verified everywhere: with the earlier conversion
the menu and farm rendered; the report and `extract.py` / `mtlharness.m` remain
available to compile and inspect programs outside the game. Program flags use
relaxed fast-math (`0x25`); strict (`0x80`) cost about 2.5 ms/frame.

### Updating to a new game version

`update.py` converts a new build from the previous converted data: a shader whose
bytes did not change is copied from the previous converted asset (identical bytes
give identical output: 72 of 72 checked between 27417433 and 27552034); the rest
are translated on every core:

```sh
(cd build/macshaders && ../shaders/venv/bin/python -I ../../native/shaders/update.py \
  ../game-<old>/Quadrillion_Carrots_Data "<old converted Data>" \
  ../../game/Quadrillion_Carrots_Data merged)
```

See `native/macplayer/README.md` for the complete update checklist.

## Tools in this folder

| File | Purpose |
|---|---|
| `macmetal.py` | Offline DXBC → Metal conversion into Unity assets (`convert`, `one`, `slim`). |
| `update.py` | Incremental conversion between game builds, reusing unchanged shaders. |
| `blob.py` | Unity shader blob parser (program records, payload headers). |
| `census.py` | Inventories every Shader / ComputeShader, subprogram and keyword in the game data. |
| `probe.py`, `metal-probe.mm` | Older research path: translate DXBC with HLSLcc into MSL and compile with Metal. |
| `extract.py`, `mtlharness.m` | Extract translated programs from converted assets and compile them standalone. |
| `stage-data.py`, `sources.py`, `disasm.py` | Stage a macOS default-resources file into a data clone; inspect DXBC sources and disassembly. |

## Older research path (kept for reference)

The first probe used UnityPy, HLSLcc (`3ea1fcd6bd0ac445bc078de0bf32f0950188577b`)
and a small Metal compiler harness. Setup from the repository root:

```sh
mkdir -p build/shaders
uv venv build/shaders/venv
uv pip install --python build/shaders/venv/bin/python UnityPy==1.25.4
git clone https://github.com/Unity-Technologies/HLSLcc.git build/shaders/HLSLcc
git -C build/shaders/HLSLcc checkout 3ea1fcd6bd0ac445bc078de0bf32f0950188577b
cmake -S build/shaders/HLSLcc -B build/shaders/hlslcc-build \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_BUILD_TYPE=Release
cmake --build build/shaders/hlslcc-build -j1
clang++ -std=c++17 -fobjc-arc -Ibuild/shaders/HLSLcc/include \
  native/shaders/metal-probe.mm -Lbuild/shaders/hlslcc-build -lhlslcc \
  -Wl,-rpath,@executable_path/hlslcc-build -framework Metal -framework Foundation \
  -o build/shaders/metal-probe
```

(The Mac player needs only the UnityPy venv plus DAISY's `pe2mac/dxbc.py`;
HLSLcc is not needed for `--urp`.)

What that census found: 183 `Shader` and 16 `ComputeShader` names, 54,543 graphic
subprogram records and 395 unique per-kernel/renderer compute variants before
deduplicating bytecode; 53,656 DXBC occurrences, 30,358 unique containers; only
32 of 32 with an `RDEF` table compiled through HLSLcc, while a sample of 48
graphic and 43 compute programs without `RDEF` all hit SIGSEGV in
`ShaderInfo::GetShaderVarFromOffset`, and the batch translator classified them
as `missing_rdef`. That path never produced bindings verified inside the game;
`macmetal.py` replaced it by translating D3D bytecode itself and writing bindings
from the serialized parameter blocks.

## Notes on the data

- Unity's own macOS player payload (`UnityPlayer.app/Contents/Resources/Data/Resources/unity default resources`)
  supplies the official platform-14 programs for engine built-ins. The game's
  `globalgamemanagers` and `boot.config` adjustments live in `native/macplayer/metal.py`.
- `stage-data.py` verifies that the 98 default-resource IDs and types match
  before installing the official macOS resource into a data clone. The clone still
  contains the game's D3D11 shaders; converted shaders are layered on top by
  `build.py`.
- The render path is URP (`Universal Render Pipeline/Lit`, SSAO, etc.), not the
  earlier built-in route. `--urp` preserves URP references in the clone.
