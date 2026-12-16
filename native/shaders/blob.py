"""Unity 6000.6 shader blob records: subprograms and parameter blocks, read and written.

Layout read from the official macOS ARM64 player (UnityPlayer.dylib, dSYM names):
  record version 0x0c1382ea, then LoadParametersFromData 0xf90da8 for a parameter block,
  ReadParametersSplit 0xf91660 (vectors, matrices), ReadResourcesSplit 0xf91fac
  (textures, UAVs, constant buffer bindings, buffers, samplers).
Subprogram record: version, gpu type, 4 stats, keyword count + aligned strings,
  code byte array (aligned), then bind channels: source map, count, (source, target) pairs.
"""
import struct

VERSION = 0x0c1382ea


class R:
    def __init__(s, b, p=0): s.b = b; s.p = p
    def u(s): v, = struct.unpack_from('<I', s.b, s.p); s.p += 4; return v
    def i(s): v, = struct.unpack_from('<i', s.b, s.p); s.p += 4; return v
    def s(s):
        n = s.u(); v = s.b[s.p:s.p + n].decode('utf-8', 'replace'); s.p += (n + 3) & ~3; return v
    def bytes(s):
        n = s.u(); v = s.b[s.p:s.p + n]; s.p += (n + 3) & ~3; return v


class W:
    def __init__(s): s.o = bytearray()
    def u(s, v): s.o += struct.pack('<I', v & 0xffffffff)
    def s(s, t):
        t = t.encode(); s.u(len(t)); s.o += t; s.o += b'\0' * (-len(t) & 3)
    def bytes(s, t): s.u(len(t)); s.o += t; s.o += b'\0' * (-len(t) & 3)


def read_params(b):
    """parameter block -> dict (all fields kept, so write_params(read_params(b)) == b)"""
    r = R(b); assert r.u() == VERSION
    def split():
        out = {}
        for kind in ('vectors', 'matrices'):
            out[kind] = [dict(name=r.s(), packed=r.u(), array=r.u(), offset=r.u()) for _ in range(r.u())]
        return out
    blocks = []
    for _ in range(r.u()):
        blk = dict(name=r.s(), size=r.u()); blk.update(split()); blk['structs'] = []
        for _ in range(r.u()):
            st = dict(name=r.s(), a=r.u(), b=r.u(), c=r.u()); st.update(split()); blk['structs'].append(st)
        blocks.append(blk)
    p = dict(blocks=blocks)
    p['textures'] = [dict(name=r.s(), bind=(r.u(), r.u()), sampler=(r.u(), r.u()), flags=r.u()) for _ in range(r.u())]
    p['uavs'] = [dict(name=r.s(), bind=(r.u(), r.u()), extra=(r.u(), r.u())) for _ in range(r.u())]
    p['cbs'] = [dict(name=r.s(), bind=(r.u(), r.u())) for _ in range(r.u())]
    p['buffers'] = [dict(name=r.s(), bind=(r.u(), r.u()), extra=(r.u(), r.u())) for _ in range(r.u())]
    p['samplers'] = [dict(a=r.u(), b=r.u(), c=r.u()) for _ in range(r.u())]
    p['rest'] = b[r.p:]
    return p


def write_params(p):
    w = W(); w.u(VERSION)
    def split(x):
        for kind in ('vectors', 'matrices'):
            w.u(len(x[kind]))
            for v in x[kind]: w.s(v['name']); w.u(v['packed']); w.u(v['array']); w.u(v['offset'])
    w.u(len(p['blocks']))
    for blk in p['blocks']:
        w.s(blk['name']); w.u(blk['size']); split(blk); w.u(len(blk['structs']))
        for st in blk['structs']: w.s(st['name']); w.u(st['a']); w.u(st['b']); w.u(st['c']); split(st)
    w.u(len(p['textures']))
    for t in p['textures']: w.s(t['name']); [w.u(v) for v in (*t['bind'], *t['sampler'], t['flags'])]
    for kind in ('uavs',):
        w.u(len(p[kind]))
        for t in p[kind]: w.s(t['name']); [w.u(v) for v in (*t['bind'], *t['extra'])]
    w.u(len(p['cbs']))
    for t in p['cbs']: w.s(t['name']); [w.u(v) for v in t['bind']]
    w.u(len(p['buffers']))
    for t in p['buffers']: w.s(t['name']); [w.u(v) for v in (*t['bind'], *t['extra'])]
    w.u(len(p['samplers']))
    for t in p['samplers']: w.u(t['a']); w.u(t['b']); w.u(t['c'])
    w.o += p['rest']
    return bytes(w.o)


def read_program(b):
    r = R(b); assert r.u() == VERSION
    g = dict(type=r.u(), stats=[r.u() for _ in range(4)])
    g['keywords'] = [r.s() for _ in range(r.u())]
    g['code'] = r.bytes()
    g['source_map'] = r.u()
    g['channels'] = [(r.i(), r.i()) for _ in range(r.u())]
    g['rest'] = b[r.p:]
    return g


def write_program(g):
    w = W(); w.u(VERSION); w.u(g['type']); [w.u(v) for v in g['stats']]
    w.u(len(g['keywords'])); [w.s(k) for k in g['keywords']]
    w.bytes(g['code']); w.u(g['source_map']); w.u(len(g['channels']))
    for a, c in g['channels']: w.u(a); w.u(c)
    w.o += g['rest']
    return bytes(w.o)


def records(seg0):
    n, = struct.unpack_from('<I', seg0)
    return list(struct.iter_unpack('<III', seg0[4:4 + n * 12]))


METAL_MAGIC = 0xf00dcafe


def metal_code(src, name, flags, binary=False):
    """Metal payload as CreateMetalShaderShaderLab 0xc31434 reads it (offsets relative to the magic):
    magic, name offset 48, version 7, source offset, five words (+0x10..+0x20), flags (+0x24), -1 (+0x28),
    two halfwords (+0x2c); then the name and the source. Flag 0x100 marks a binary metallib
    (CreateFromShaderLabSource 0xc2fa00 -> CreateMTLLibraryFromBinary)."""
    nm = name.encode() + b'\0'
    body = src if binary else src.encode() + b'\0'
    hdr = struct.pack('<IIII5IIiI', METAL_MAGIC, 48, 7, 48 + len(nm), 0, 0, 0, 0, 0,
                      flags | (0x100 if binary else 0), -1, 0)
    return hdr + nm + body


def parse_metal_code(code):
    m, no, ver, so = struct.unpack_from('<IIII', code, 0)
    assert m == METAL_MAGIC
    extra = struct.unpack_from('<5IIiI', code, 16)
    return dict(name_off=no, version=ver, src_off=so, words=extra[:5], flags=extra[5], w28=extra[6], w2c=extra[7],
                name=code[no:code.index(b'\0', no)].decode(), source=code[so:])


def read_record(b):
    """('params', dict) or ('program', dict): the record kind is the parse that consumes it exactly"""
    try:
        p = read_params(b)
        if not p['rest']: return 'params', p
    except Exception:
        pass
    g = read_program(b)
    if g['rest']: raise ValueError('record is neither a parameter block nor a subprogram')
    return 'program', g
