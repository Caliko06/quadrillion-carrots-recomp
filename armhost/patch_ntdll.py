#!/usr/bin/env python3
"""Route ntdll's x64 syscall stubs to their ARM64EC entries in the isolated runtime.

Each stub is: mov r10,rcx; mov eax,ID; test byte [0x7ffe0308],1; jne; syscall; ret; int 2e; ret
This Wine build has no KUSER_SHARED_DATA at 0x7ffe0000 (it lives at 0x17ffe0000), so the test
faults. Only the 8-byte test is replaced, by `jmp rel32` to the ARM64EC function that the DLL's own
CHPE redirection table pairs with the stub: the same tail jump the .hexpthk thunks use.
The syscall ID stays in place because FEX may read it. Original kept as ntdll.dll.orig.

  patch_ntdll.py <build/fex>            patch (idempotent)
  patch_ntdll.py <build/fex> --restore  put the original back
"""
import os, shutil, struct, sys
from pathlib import Path

TAIL = bytes.fromhex("f604250803fe7f01" "7503" "0f05" "c3" "cd2e" "c3")


def patch(data):
    d = bytearray(data)
    u32 = lambda o: struct.unpack_from("<I", d, o)[0]
    pe = u32(0x3C)
    nsec, optsz = struct.unpack_from("<H", d, pe + 6)[0], struct.unpack_from("<H", d, pe + 20)[0]
    opt = pe + 24
    base = struct.unpack_from("<Q", d, opt + 24)[0]
    secs = [struct.unpack_from("<4I", d, opt + optsz + 40 * i + 8) for i in range(nsec)]

    def off(rva):
        for vsize, va, rsize, raw in secs:
            if va <= rva < va + min(vsize, rsize):
                return raw + rva - va
        raise ValueError(f"unmapped rva {rva:#x}")

    cfg = off(u32(opt + 112 + 10 * 8))
    meta = off(struct.unpack_from("<Q", d, cfg + 0xC8)[0] - base)
    cmap, ncmap, redir, nredir = u32(meta + 4), u32(meta + 8), u32(meta + 16), u32(meta + 0x34)
    ranges = [struct.unpack_from("<II", d, off(cmap) + 8 * i) for i in range(ncmap)]
    kind = lambda rva: next((s & 3 for s, n in ranges if s & ~3 <= rva < (s & ~3) + n), None)
    stubs = d.count(TAIL)
    done = wrappers = 0
    for i in range(nredir):
        src, dst = struct.unpack_from("<II", d, off(redir) + 8 * i)
        o = off(src)
        if d[o:o + 4] != b"\x4c\x8b\xd1\xb8" or d[o + 8:o + 24] != TAIL:
            continue
        ident, t = u32(o + 4), off(dst)
        # ARM64EC target: preceded by the offset of its entry thunk (low bits 01). It is either the
        # bare syscall (movz x8,#ID) or one of Wine's 18 wrappers that convert an x64 CONTEXT.
        thunk = u32(t - 4)
        assert kind(src) == 2 and kind(dst) == 1 and thunk & 3 == 1 and kind(dst + (thunk & ~3)) == 1, hex(src)
        wrappers += u32(t) != 0xD2800008 | ident << 5
        d[o + 8:o + 16] = b"\xe9" + struct.pack("<i", dst - (src + 13)) + b"\xcc" * 3
        done += 1
    assert done == stubs and TAIL not in d and wrappers in (0, 18), f"patched {done} of {stubs}, {wrappers} wrappers"
    return bytes(d), done


def main():
    b = Path(sys.argv[1])
    for f in (b / "runtime/install/lib/wine/aarch64-windows/ntdll.dll",
              b / "prefix/drive_c/windows/system32/ntdll.dll"):
        if not f.exists():
            continue
        orig = f.with_name("ntdll.dll.orig")
        if "--restore" in sys.argv:
            if orig.exists():
                os.replace(orig, f)
                print("restored", f)
            continue
        out, n = patch(f.read_bytes())
        if not n:
            print("already patched", f)
            continue
        shutil.copy2(f, orig)
        tmp = f.with_name("ntdll.dll.tmp")
        tmp.write_bytes(out)
        shutil.copymode(f, tmp)
        os.replace(tmp, f)
        print(f"patched {n} syscall stubs in {f}")


main()
