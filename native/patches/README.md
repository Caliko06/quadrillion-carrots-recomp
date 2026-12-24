# native/patches

`daisy-v1.3-carrots.diff` is the patch applied to DAISY v1.3 (`ad7f83d`) to lift
Quadrillion Carrots and link the lifted Windows code into the Mac player:

```sh
git clone https://github.com/nullmoth/daisy build/daisy-src
git -C build/daisy-src checkout ad7f83d
git -C build/daisy-src apply ../../native/patches/daisy-v1.3-carrots.diff
```

It touches `pe2mac/lift_a64.py`, `tools/daisy64.py`, `runtime/arm64/x86cpu.h`
and the `w64/` Win32, Steam, D3D11 and syscall shims.

## License

This patch is a modification of DAISY and contains context from DAISY's source.
It is **not** MIT-licensed: it is distributed under the **PolyForm Noncommercial
License 1.0.0** (https://polyformproject.org/licenses/noncommercial/1.0.0), the
same license as DAISY.

Required Notice: Copyright (c) 2026 NullMoth Systems (https://nullmothsystems.com)
