"""The C library copies inside the game's modules ("guest_hex name"), which the lifter replaces with native ones
(DAISY_A64_CRT). UnityPlayer's come from its public symbols; GameAssembly's and baselib's are found by the same code,
with addresses and immediates masked. Needs capstone.
usage: python3 -I -B native/tools/crtfind.py <UnityPlayer.sym> <UnityPlayer.dll> <GameAssembly.dll> <baselib.dll> > crt.txt"""
import re, struct, sys
import capstone
def load(p):
    b = open(p, 'rb').read(); pe = struct.unpack_from('<I', b, 0x3c)[0]; n = struct.unpack_from('<H', b, pe + 6)[0]; opt = struct.unpack_from('<H', b, pe + 20)[0]
    secs = [struct.unpack_from('<8sIIII', b, pe + 24 + opt + 40 * i) for i in range(n)]
    t = next(s for s in secs if s[0].startswith(b'.text')); return b, t[2], b[t[4]:t[4] + min(t[1], t[3])]
def pattern(code, rva, n=12):
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64); md.detail = True; out = b''; got = 0
    for i in md.disasm(code[rva - ROOT:rva - ROOT + 200], rva):
        bs = bytearray(i.bytes); masks = []
        if i.disp_size == 4: masks.append((i.disp_offset, 4))
        if i.imm_size == 4: masks.append((i.imm_offset, 4))
        piece = b''; k = 0
        while k < len(bs):
            m = next((x for x in masks if x[0] == k), None)
            if m: piece += b'.' * m[1]; k += m[1]
            else: piece += re.escape(bytes([bs[k]])); k += 1
        out += piece; got += 1
        if got >= n or i.mnemonic == 'ret': break
    return re.compile(out, re.S)
WANT = ['memcpy', 'memmove', 'memset', 'memcmp', 'memchr', 'strlen', 'strcmp', 'strncmp']
syms = {}
for l in open(sys.argv[1]):
    a, _, name = l.rstrip('\n').partition(' ')
    if name in WANT: syms[name] = int(a, 16)
_, ROOT, utext = load(sys.argv[2])
out = []
for name, rva in syms.items():
    out.append((0x10009000000 + rva, name))
    pat = pattern(utext, rva)
    for base, path in ((0x10011000000, sys.argv[3]), (0x1000e000000, sys.argv[4])):
        _, va, text = load(path); hits = [va + m.start() for m in pat.finditer(text)]
        print(name, path.split('/')[-1], [hex(h) for h in hits][:4], file=sys.stderr)
        if len(hits) == 1: out.append((base + hits[0], name))
for a, n in sorted(out): print(f'{a:x} {n}')
