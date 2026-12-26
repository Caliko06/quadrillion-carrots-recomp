#!/usr/bin/env python3
"""Burst for the Mac player: lib_burst_generated.dll (the game's Windows Burst library) lifted to ARM64 with
native/tools/lift.py and linked into lib_burst_generated.bundle, which the Mac UnityPlayer loads from Contents/PlugIns.
  python3 native/burst/burstlib.py [methods.txt]     -> build/burst/lib_burst_generated.bundle
The library has no imports: everything it needs from the engine comes through the resolver burst.initialize is given,
by icall name; those names are called with their IL2CPP signatures (methods.txt, the game's own metadata) so that
floats and bytes land where AAPCS64 wants them. The SSE2 variant is used (the CPU level probe answers 2)."""
import sys, os, re, struct, subprocess, collections, pefile
here = os.path.dirname(os.path.abspath(__file__)); root = os.path.dirname(os.path.dirname(here))
sys.path.insert(0, root + '/native/tools'); from lift import Image, Fn, Unsup; import guestaddr
from capstone.x86 import X86_REG_RIP
DLL = root + '/game/Quadrillion_Carrots_Data/Plugins/x86_64/lib_burst_generated.dll'
METHODS = sys.argv[1] if len(sys.argv) > 1 else root + '/build/macplayer/methods.txt'
out = root + '/build/burst'; os.makedirs(out, exist_ok=True)
im = Image(DLL); pe = pefile.PE(DLL)
ex = {s.name.decode(): s.address for s in pe.DIRECTORY_ENTRY_EXPORT.symbols}
LEVEL = guestaddr.find(DLL, guestaddr.BURST_LEVEL)   # returns the CPU feature level: 6/7 picks the AVX2 code, anything else SSE2
# every function the exception directory names, the AVX2 ones included (unliftable ones become traps; never reached)
starts = sorted({f[0] for f, ch in zip(im.fn, im.chained) if not ch})
src = {}; bad = collections.Counter(); trap = []; taken = set()
TEXT = im.sections['.text']
def lifted(a):
    f = Fn(im, a); t = f.emit()
    for k in f.ins.values():   # functions whose address is taken (leaf functions have no unwind entry, so no directory entry)
        if k.mnemonic == 'lea' and k.operands[1].mem.base == X86_REG_RIP:
            x = k.address + k.size + k.operands[1].mem.disp
            if TEXT[0] <= x < TEXT[1]: taken.add(x)
    return t
for a in starts:
    if a == LEVEL: continue
    try: src[a] = lifted(a)
    except Unsup as e: bad[str(e)] += 1; trap.append(a)
    except Exception as e: bad['error ' + type(e).__name__] += 1; trap.append(a)
print(f'{len(src)} functions lifted, {len(trap)} traps', dict(bad.most_common(8)))
while True:   # direct targets outside the directory, to closure
    calls = set()
    for t in src.values(): calls |= {int(x, 16) for x in re.findall(r'F_([0-9a-f]+)\(c\)', t)}
    missing = sorted((calls | taken) - set(src) - set(trap) - {LEVEL})
    if not missing: break
    print('lifting', len(missing), 'more (called or address taken)')
    for a in missing:
        try: src[a] = lifted(a)
        except Exception as e: trap.append(a); bad[str(e)] += 1
print('not VEX among the traps:', {k: v for k, v in bad.items() if not k.startswith('v') and k not in ('cpuid', 'xgetbv')})
# icall signatures from the game's metadata
sig = collections.defaultdict(list)
for l in open(METHODS):
    m = re.match(r'[0-9a-f]+ (static )?(\S+) (\S+::\S+?)\((.*)\)$', l.strip())
    if m: sig[m[3]].append((bool(m[1]), m[2], [p.strip() for p in m[4].split(',') if p.strip()]))
def kind(t):
    if t.endswith(('&', '*')): return 'i'
    return {'System.Single': 'f', 'System.Double': 'd', 'System.Boolean': 'b', 'System.Byte': 'b', 'System.SByte': 'b',
            'System.Int16': 'h', 'System.UInt16': 'h', 'System.Char': 'h', 'System.Void': 'v'}.get(t, 'i')
names = sorted({s.decode() for s in re.findall(rb'([A-Za-z_][\w.]*::[\w]+)\0', im.img)} | {'burst_abort'})
ext = []
for n in names:
    ov = sig.get(n, [])
    shapes = {(('' if st else 'i') + ''.join(kind(p) for p in ps), kind(r)) for st, r, ps in ov}
    if len(shapes) > 1: print('overloads differ:', n, shapes)
    args, ret = sorted(shapes)[0] if shapes else ('iiiiiiii', 'i')   # burst_abort and unknowns: plain integers
    ok = len(args) <= 8 and sum(k in 'fd' for k in args) <= 8
    ext.append((n, args if ok else '!', ret))
print(len(ext), 'externals;', 'with floats:', [n.split('::')[-1] for n, a, r in ext if set(a + r) & set('fd')], 'not carried:', [n for n, a, r in ext if a == '!'])
open(out + '/image.bin', 'wb').write(bytes(im.img))
fns = sorted(src)
hashes = sorted(n for n in ex if re.fullmatch('[0-9a-f]{32}', n))
with open(out + '/lifted.c', 'w') as f:
    f.write('#include "lift_rt.h"\n' + ''.join(f'void F_{a:x}(C*);' for a in sorted(set(fns) | set(trap) | {LEVEL})) + '\n')
    for a in fns: f.write(src[a] + '\n')
    for a in trap: f.write(f'void F_{a:x}(C*c){{lift_trap(c,{a:#x});}}\n')
    f.write(f'void F_{LEVEL:x}(C*c){{c->r[0]=2;c->r[4]+=8;}}\n')   # SSE2
    f.write('typedef struct{u32 rva;void(*fn)(C*);}Fun;\nconst Fun burst_fns[]={' + ','.join(f'{{{a:#x},F_{a:x}}}' for a in sorted(set(fns) | set(trap) | {LEVEL})) + '};\n')
    f.write(f'const unsigned burst_nfns={len(set(fns) | set(trap) | {LEVEL})};\n')
    f.write('typedef struct{const char*name;const char*args;char ret;}Ext;\nconst Ext burst_ext[]={' + ','.join(f'{{"{n}","{a}",\'{r}\'}}' for n, a, r in ext) + f'}};\nconst unsigned burst_next={len(ext)};\n')
    f.write(f'const u32 burst_init_rva={ex["burst.initialize"]:#x}, burst_img_size={len(im.img):#x};\n')
with open(out + '/exports.s', 'w') as f:
    f.write('.section __DATA,__const\n.p2align 14\n.globl _burst_image\n_burst_image:\n.incbin "image.bin"\n')
with open(out + '/exports.c', 'w') as f:   # each entry point the player looks up by name: its rva, then the common entry
    f.write('#include "lift_rt.h"\nu64 burst_enter(u32,u64,u64,u64,u64,u64,u64,u64,u64);\n#define E __attribute__((visibility("default")))\n')
    for n in hashes:
        f.write(f'E u64 E_{n}(u64 a,u64 b,u64 d,u64 e,u64 g,u64 h,u64 i,u64 j) __asm__("_{n}");\n'
                f'u64 E_{n}(u64 a,u64 b,u64 d,u64 e,u64 g,u64 h,u64 i,u64 j){{return burst_enter({ex[n]:#x},a,b,d,e,g,h,i,j);}}\n')
flags = ['-arch', 'arm64', '-mmacosx-version-min=14.0', '-O2', '-ffp-contract=off', '-fno-strict-aliasing', '-w', '-I', root + '/native']
subprocess.run(['clang', *flags, '-c', out + '/lifted.c', '-o', out + '/lifted.o'], check=True)
subprocess.run(['clang', *flags, '-c', here + '/rt.c', '-o', out + '/rt.o'], check=True)
subprocess.run(['clang', *flags, '-c', out + '/exports.c', '-o', out + '/entries.o'], check=True)
subprocess.run(['clang', '-arch', 'arm64', '-mmacosx-version-min=14.0', '-c', out + '/exports.s', '-o', out + '/exports.o'], check=True, cwd=out)
subprocess.run(['clang', '-arch', 'arm64', '-mmacosx-version-min=14.0', '-dynamiclib', '-o', out + '/lib_burst_generated.bundle', out + '/rt.o', out + '/lifted.o', out + '/entries.o', out + '/exports.o',
                '-Wl,-install_name,@rpath/lib_burst_generated.bundle'], check=True)
subprocess.run(['codesign', '-fs', '-', out + '/lib_burst_generated.bundle'], check=True)
print('built', out + '/lib_burst_generated.bundle', len(hashes), 'entry points')
