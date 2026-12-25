"""Add Metal (shader platform 14) programs to the game's Shader objects, offline, from their D3D11 programs.

  macmetal.py convert <data dir> <out dir> [--used <learn dir>]   clone data, add Metal to every Shader
  macmetal.py one <dxbc> <out.metal>                              translate one DXBC (bindings at D3D registers)

How the official macOS player binds a Metal program (UnityPlayer.dylib 6000.6.11f1, names from the dSYM):
  - CreateMetalShaderShaderLab 0xc31434 reads the payload header; CreateFromShaderLabSource 0xc2f8fc compiles
    the source (or a metallib with flag 0x100) and copies GpuProgramParameters from the serialized parameter
    blocks (0xc2faa4): resources bind by the serialized slots, not by reflection.
  - CreateRenderPipeline 0xc32b20 matches vertex channels to the function's vertexAttributes by index; the
    official channels use target 13 + attribute index.
  - GetShaderGenerateFunctionConstants 0xc3061c sets function constant 0 to the subpass input remap and 1 to the
    colour output remap (one nibble per target); flag 0x20 says the source reads it (CreateFunctionAndCache 0xc30bc4).
Translation is pe2mac/dxbc.py (DAISY, the native port's translator): constant buffers stay raw uint4 arrays, so
their layout is the D3D11 layout the serialized parameter blocks already describe.
Slots: constant buffers -> buffer(0..) without holes (buffer_plan); texture tN -> texture(N); sampler sN -> sampler(N), or a constexpr
sampler when the blocks name it inline; buffers (t or u registers) -> buffer slots after the last constant buffer.
"""
import argparse, concurrent.futures, hashlib, json, multiprocessing, os, re, shutil, struct, subprocess, sys
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parents[1] / 'build' / 'daisy-src' / 'pe2mac'))
import blob
import dxbc

FUNC = 'xlatMtlMain'
D3D_VS, D3D_PS = (15, 16), (17, 18)
METAL_VS, METAL_FS = 23, 24
FLAGS = 0x25   # what official 6000.6 programs carry (bit 2: no buffer upgrade pass)
STRICT = 0x80  # no fast math (0xc2ff54). Not used: it cost 2.5 ms of GPU per frame (17.0 -> 14.5) for the same picture
FLAG_REMAP = 0x20     # source reads rp_output_remap_mask or rp_input_remap_mask
# Unity ShaderChannel -> D3D semantic (the D3D11 channel target is a fixed function of the source channel)
CHANNEL_SEMANTIC = {0: ('POSITION', 0), 1: ('NORMAL', 0), 2: ('TANGENT', 0), 3: ('COLOR', 0),
                    **{4 + n: ('TEXCOORD', n) for n in range(8)}, 12: ('BLENDWEIGHTS', 0), 13: ('BLENDINDICES', 0)}
ATTRIB0 = 13


class Unsupported(Exception):
    pass


def inline_sampler(kind):
    """InlineSamplerType bits as serialized: filter 0-1, wrap U/V/W 2-7 (repeat, clamp, mirror, mirror once),
    compare 8. Emitted as HLSLcc's Metal backend does (toMetalDeclaration.cpp EmitInlineSampler)."""
    f, wraps, cmp = kind & 3, [(kind >> s) & 3 for s in (2, 4, 6)], kind >> 8 & 1
    if kind >> 9: raise Unsupported(f'inline sampler bits {kind:#x}')
    name = {0: 'repeat', 1: 'clamp_to_edge', 2: 'mirrored_repeat', 3: 'mirrored_repeat'}
    out = ['compare_func::greater_equal'] if cmp else []
    out.append({0: 'filter::nearest,mip_filter::nearest', 1: 'filter::linear,mip_filter::nearest',
                2: 'filter::linear,mip_filter::linear'}.get(f) or 'filter::linear,mip_filter::linear')
    if len(set(wraps)) == 1: out.append(f'address::{name[wraps[0]]}')
    else: out.append('s_address::%s,t_address::%s,r_address::%s' % tuple(name[w] for w in wraps))
    return ','.join(out)


FBINPUT = '_UnityFBInput'


def fb_input(t):
    return t['name'].startswith(FBINPUT) and not t['flags'] & 1   # a multisampled one stays a texture


def merged(params, common):
    """resources one program sees: its parameter block plus the pass-wide common parameters"""
    cbs = {c['bind'][1]: c['name'] for c in params['cbs']}
    cb_d3d = common.get('_d3d_cb', {})   # pass-wide constant buffers: Metal slot -> D3D register (stage_common)
    common_cb = {cb_d3d.get(c['m_Binding']['m_Slot'], c['m_Binding']['m_Slot']): c for c in common.get('m_ConstantBufferBindings', [])}
    for k, c in common_cb.items(): cbs[k] = c['m_NameIndex']
    tex = {t['bind'][1]: dict(dim=t['flags'] >> 1, ms=t['flags'] & 1) for t in params['textures']}
    for t in common.get('m_TextureParams', []): tex[t['m_Binding']['m_Slot']] = dict(dim=t['m_Dim'], ms=int(t['m_MultiSampled']))
    bufs = {b['bind'][1] for b in params['buffers']}
    # pass-wide buffers: D3D register -> Metal slot (moved by stage_common when it meets a pass-wide constant buffer)
    cmap = common.get('_d3d_slot', {})
    cbuf = {b['m_Binding']['m_Slot']: cmap.get(b['m_Binding']['m_Slot'], b['m_Binding']['m_Slot']) for b in common.get('m_BufferParams', [])}   # Metal slot -> D3D register
    uavs = {u['bind'][1] for u in params['uavs']} | {u['m_Binding']['m_Slot'] for u in common.get('m_UAVParams', [])}
    inl = {s['b']: s['c'] for s in params['samplers']}
    for s in common.get('m_Samplers', []): inl[s['m_Binding']['m_Slot']] = s['sampler']
    # subpass inputs: D3D11 binds the attachment as a texture _UnityFBInput<n>; Metal reads it from tile memory instead
    fb = {str(t['bind'][1]): int(t['name'][len(FBINPUT):]) for t in params['textures'] if fb_input(t)}
    common_cbs = {str(k): c['m_Binding']['m_Slot'] for k, c in common_cb.items()}   # D3D register -> Metal slot
    return dict(cbs=cbs, common_cbs=common_cbs, tex=tex, bufs=bufs, common_bufs=set(cbuf), common_buf_slot={str(d3d): metal for metal, d3d in cbuf.items()},
                uavs=uavs, inline=inl, fb=fb)


def buffer_plan(res):
    """Metal buffer slot for every constant buffer ('cb', reg) and buffer ('t', reg) of one program.
    The player takes a constant buffer's slot as its position in the list of constant buffers the bound programs
    registered (ApplyConstantBuffer 0xc36b18 -> PrepareConstantBuffer 0xc0e488, no bounds check; the list is filled by
    MetalContext::SetShaders 0xc39fb4). So they are numbered from 0 without holes: the pass-wide ones first, then the
    program's own. A D3D register with holes below it reads past the list (bus error). Buffers come after them."""
    if res['uavs']: raise Unsupported('UAV in a graphics program')
    plan = {('t', int(k)): v for k, v in res['common_buf_slot'].items()}
    plan.update({('cb', int(k)): v for k, v in res['common_cbs'].items()})
    own = sorted(k for k in res['cbs'] if str(k) not in res['common_cbs'])
    plan.update({('cb', k): len(res['common_cbs']) + i for i, k in enumerate(own)})
    base = max(plan.values(), default=-1) + 1
    plan.update({('t', k): base + i for i, k in enumerate(sorted(res['bufs'] - set(int(x) for x in res['common_buf_slot'])))})
    if len(set(plan.values())) != len(plan): raise Unsupported('two buffers on one slot')
    if plan and max(plan.values()) > 30: raise Unsupported('more than 31 buffer slots')
    return plan


ARG = re.compile(r'(\b(cb|t|u|s)(\d+) \[\[(buffer|texture|sampler)\()(\d+)(\)\]\])')


def translate(code, kind, res):
    """D3D11 bytecode -> (MSL source, binding record). res: merged() of the program's serialized parameters."""
    try:
        text, bind = dxbc.rewrite(code, FUNC)
    except dxbc.Bad as e:
        raise Unsupported(str(e))
    if kind == 'vs':
        text = text.replace('[[position]]', '[[position, invariant]]')
    if bind.get('lens', -1) >= 0: raise Unsupported('buffer length table')
    plan = buffer_plan(res)
    used = Counter()

    def slot(m):
        pre, r, k, space, _, post = m.groups(); k = int(k)
        if r == 'cb':
            if ('cb', k) not in plan: raise Unsupported(f'cb{k} has no serialized parameter')
            new = plan[('cb', k)]
        elif r == 's': new = k
        elif r == 't' and space == 'texture': new = k
        elif r == 't' and space == 'buffer':
            if ('t', k) not in plan: raise Unsupported(f'buffer t{k} has no serialized parameter')
            new = plan[('t', k)]
        else: raise Unsupported(f'{r}{k} in {space}')
        used[(space, new)] += 1
        return f'{pre}{new}{post}'
    text = ARG.sub(slot, text)
    if any(n > 1 for n in used.values()): raise Unsupported('two resources on one slot')
    # inline samplers become constexpr samplers, like Unity's own Metal output
    glob = []
    for k, kd in sorted(res['inline'].items()):
        decl = f'sampler s{k} [[sampler({k})]]'
        if decl not in text: continue
        text = text.replace(', ' + decl, '').replace(decl + ', ', '').replace(decl, '')
        glob.append(f'constexpr sampler s{k}({inline_sampler(kd)});')
    flags = FLAGS
    ins = []
    for k, n in sorted(res.get('fb', {}).items()):
        text, hit = re.subn(rf'texture2d<(\w+)(?:, access::\w+)?> t{k} \[\[texture\({k}\)\]\]', rf'vec<\1, 4> fb{k} [[color(rp_input_remap_{n})]]', text)
        if not hit: continue
        text = re.sub(rf'\bt{k}\.read\((?:[^()]|\([^()]*\))*\)', f'fb{k}', text)
        if re.search(rf'\bt{k}\b', text): raise Unsupported('subpass input used as a texture')
        ins.append(n)
    if ins:
        glob.append('constant uint32_t rp_input_remap_mask [[ function_constant(0) ]];')
        glob += [f'constant const uint rp_input_remap_{n} = (rp_input_remap_mask >> {4 * n}) & 0xF;' for n in sorted(set(ins))]
        flags |= FLAG_REMAP
    if kind == 'ps':
        outs = sorted({int(n) for n in re.findall(r'\[\[color\((\d+)\)\]\]', text)})
        if outs:
            glob.insert(0, 'constant uint32_t rp_output_remap_mask [[ function_constant(1) ]];')
            glob[1:1] = [f'constant const uint rp_output_remap_{n} = (rp_output_remap_mask >> {4 * n}) & 0xF;' for n in outs]
            text = re.sub(r'\[\[color\((\d+)\)\]\]', lambda m: f'[[color(rp_output_remap_{m[1]})]]', text)
            flags |= FLAG_REMAP
    if glob:
        at = text.index('using namespace metal;\n') + len('using namespace metal;\n')
        text = text[:at] + '\n'.join(glob) + '\n' + text[at:]
    return text, bind, flags


def vertex_channels(channels, isgn):
    regs = {(e['name'].upper(), e['idx']): e['reg'] for e in isgn}
    out = []
    for src, _ in channels:
        sem = CHANNEL_SEMANTIC.get(src)
        if sem is None: raise Unsupported(f'channel {src}')
        reg = regs.get(sem) if sem[0] != 'BLENDWEIGHTS' else regs.get(sem, regs.get(('BLENDWEIGHT', 0)))
        if reg is None: continue   # declared by the pass but not read by this program
        out.append((src, ATTRIB0 + reg))
    return out


def metal_params(params, res):
    plan = buffer_plan(res)
    p = json.loads(json.dumps(params, default=lambda b: b.hex()))
    p['rest'] = params['rest']
    for b in p['buffers']: b['bind'] = (b['bind'][0], plan[('t', b['bind'][1])])
    p['textures'] = [t for t in p['textures'] if not fb_input(t)]
    for t in p['textures']: t['bind'] = tuple(t['bind']); t['sampler'] = tuple(t['sampler'])
    for c in p['cbs']: c['bind'] = (c['bind'][0], plan[('cb', c['bind'][1])])
    for u in p['uavs']: u['bind'] = tuple(u['bind']); u['extra'] = tuple(u['extra'])
    for b in p['buffers']: b['extra'] = tuple(b['extra'])
    return blob.write_params(p)


COMPUTE_MAGIC = 0xdeadcafe
COMPUTE_FUNC = 'computeMain'   # GfxDeviceMetal::CreateComputeProgram 0xc22ea4 asks for this name
TGSM = re.compile(r', threadgroup uint \*(g\d+) \[\[threadgroup\(\d+\)\]\]')


def compute_code(src, threads, fast=False):
    """payload as GfxDeviceMetal::CreateComputeProgram 0xc22c14 reads it: magic, version 2, source offset,
    thread group x/y/z (u16), flags (u16): bit 0 skips the buffer upgrade pass, bit 2 turns fast math off."""
    x, y, z = threads
    return struct.pack('<IIIHHHH', COMPUTE_MAGIC, 2, 20, x, y, z, 1 | (0 if fast else 4)) + src.encode() + b'\0'


def translate_compute(code, u):
    """one D3D11 compute variant -> (MSL, Metal bind points by resource kind, thread group size)"""
    try:
        text, bind = dxbc.rewrite(code, COMPUTE_FUNC)
    except dxbc.Bad as e:
        raise Unsupported(str(e))
    if bind.get('lens', -1) >= 0: raise Unsupported('buffer length table')
    cbs = [c['bindPoint'] for c in u['cbs']]
    base = max(cbs, default=-1) + 1
    tin = sorted(b['bindPoint'] for b in u['inBuffers'])
    uout = sorted(b['bindPoint'] for b in u['outBuffers'] if b['texDimension'] == -1)
    bufs = {('t', k): base + i for i, k in enumerate(tin)}
    bufs.update({('u', k): base + len(tin) + i for i, k in enumerate(uout)})
    tex = [t['bindPoint'] for t in u['textures']]
    tbase = max(tex, default=-1) + 1
    utex = {k: tbase + i for i, k in enumerate(sorted(b['bindPoint'] for b in u['outBuffers'] if b['texDimension'] != -1))}
    if bufs and max(bufs.values()) > 30: raise Unsupported('more than 31 buffer slots')
    used = Counter()

    def slot(m):
        pre, r, k, space, _, post = m.groups(); k = int(k)
        if r in ('cb', 's') or (r == 't' and space == 'texture'): new = k
        elif space == 'buffer':
            if (r, k) not in bufs: raise Unsupported(f'{r}{k} buffer has no serialized parameter')
            new = bufs[(r, k)]
        elif r == 'u' and space == 'texture':
            if k not in utex: raise Unsupported(f'u{k} texture has no serialized parameter')
            new = utex[k]
        else: raise Unsupported(f'{r}{k} in {space}')
        used[(space, new)] += 1
        return f'{pre}{new}{post}'
    text = ARG.sub(slot, text)
    if any(n > 1 for n in used.values()): raise Unsupported('two resources on one slot')
    glob = []
    for s in u['builtinSamplers']:
        k = s['bindPoint']; decl = f'sampler s{k} [[sampler({k})]]'
        if decl not in text: continue
        text = text.replace(', ' + decl, '').replace(decl + ', ', '').replace(decl, '')
        glob.append(f'constexpr sampler s{k}({inline_sampler(s["sampler"])});')
    # thread group memory as arrays in the kernel, as Unity's own kernels declare it (the player sets no lengths)
    sizes = dict(zip([m for m in TGSM.findall(text)], bind['tgsm']))
    text = TGSM.sub('', text)
    if sizes:
        at = text.index('{\n', text.index(f'kernel void {COMPUTE_FUNC}(')) + 2
        text = text[:at] + ''.join(f'    threadgroup uint {n}[{b // 4}];\n' for n, b in sizes.items()) + text[at:]
    if glob:
        at = text.index('using namespace metal;\n') + len('using namespace metal;\n')
        text = text[:at] + '\n'.join(glob) + '\n' + text[at:]
    threads = bind['threads'] or list(u['threadGroupSize'])
    if list(threads) != list(u['threadGroupSize']): raise Unsupported('thread group size differs from the serialized one')
    points = dict(cbs=cbs, inBuffers={k: bufs[('t', k)] for k in tin}, outBuffers={k: bufs[('u', k)] for k in uout},
                  outTextures=utex)
    return text, points, threads


def stage_common(prog, params_at):
    """Number one stage's pass-wide buffers for Metal (see buffer_plan): constant buffers from 0, buffers after the most
    constant buffers any program of the stage has. This rewrites the common parameters, so the D3D11 programs of the
    pass no longer match them: the converted files are for the Metal player."""
    cp = prog['m_CommonParameters']
    regs = {c['m_Binding']['m_Slot'] for c in cp['m_ConstantBufferBindings']}; own = 0
    for grp, pbi in zip(prog['m_PlayerSubPrograms'], prog['m_ParameterBlobIndices']):
        for e, pb in zip(grp, pbi):
            if e['m_GpuProgramType'] in D3D_VS + D3D_PS:
                own = max(own, len({c['bind'][1] for c in params_at(pb)['cbs']} - regs))
    for key, items, base in (('_d3d_cb', cp['m_ConstantBufferBindings'], 0), ('_d3d_slot', cp['m_BufferParams'], len(regs) + own)):
        cp[key] = {}   # Metal slot -> D3D register, read by merged(); removed before saving
        for i, b in enumerate(sorted(items, key=lambda b: b['m_Binding']['m_Slot'])):
            cp[key][base + i] = b['m_Binding']['m_Slot']; b['m_Binding']['m_Slot'] = base + i


def fnv(b):
    h = 0xcbf29ce484222325
    for x in b: h = (h ^ x) * 0x100000001b3 & 2**64 - 1
    return h


CHUNK = 1 << 20   # Unity decompresses a chunk the first time one of its records is needed and keeps it in memory


def replace_blob(t, records):
    """make Metal the only platform of a Shader typetree: its records in chunks, the D3D11 variants removed.
    One chunk per shader cost 3 GB of memory in the game (895 MB for Lit alone)"""
    import lz4.block
    entries, chunks, body = [], [], bytearray()
    start = 4 + 12 * len(records)   # chunk 0 begins with the table; offsets count from the start of their own chunk
    for b in records:
        if body and len(body) + len(b) > CHUNK: chunks.append(bytes(body)); body = bytearray(); start = 0
        entries.append((start + len(body), len(b), len(chunks))); body += b; body += b'\0' * (-len(body) & 3)
    chunks.append(bytes(body))
    chunks[0] = struct.pack('<I', len(records)) + b''.join(struct.pack('<III', *e) for e in entries) + chunks[0]
    packed = [lz4.block.compress(c, mode='high_compression', store_size=False) for c in chunks]
    offsets, at = [], 0
    for c in packed: offsets.append(at); at += len(c)
    pi = t['platforms'].index(14) if 14 in t['platforms'] else t['platforms'].index(4)
    if 'stageCounts' in t and len(t['stageCounts']) == len(t['platforms']): t['stageCounts'] = [t['stageCounts'][pi]]
    t['platforms'] = [14]; t['offsets'] = [offsets]
    t['compressedLengths'] = [[len(c) for c in packed]]; t['decompressedLengths'] = [[len(c) for c in chunks]]
    data = b''.join(packed)
    t['compressedBlob'] = list(data) if isinstance(t['compressedBlob'], list) else data
    for ss in t['m_ParsedForm']['m_SubShaders']:
        for ps in ss['m_Passes']:
            for stage, prog in ps.items():
                if not stage.startswith('prog') or not isinstance(prog, dict) or 'm_PlayerSubPrograms' not in prog: continue
                for grp, pbi in zip(prog['m_PlayerSubPrograms'], prog['m_ParameterBlobIndices']):
                    keep = [(e, b) for e, b in zip(grp, pbi) if e['m_GpuProgramType'] in (METAL_VS, METAL_FS)]
                    grp[:] = [e for e, _ in keep]; pbi[:] = [b for _, b in keep]


def relaxed(record):
    """clear STRICT in a Metal program record (parameter blocks have no Metal header and pass through)"""
    at = record.find(struct.pack('<I', blob.METAL_MAGIC))
    if at < 0: return record
    flags, = struct.unpack_from('<I', record, at + 0x24); b = bytearray(record)
    struct.pack_into('<I', b, at + 0x24, flags & ~STRICT); return bytes(b)


def slim(src, dst):
    """rewrite already converted assets with replace_blob, without translating again"""
    import UnityPy
    from census import segments
    env = UnityPy.load(str(src))
    for obj in env.objects:
        if obj.class_id == 55640938: warmup(obj)
        if obj.type.name != 'Shader': continue
        t = obj.read_typetree()
        if 14 not in t['platforms']: continue
        segs = list(segments(t, t['platforms'].index(14)))
        replace_blob(t, [relaxed(segs[c][o:o + n]) for o, n, c in blob.records(segs[0])])
        obj.save_typetree(t)
    dst.parent.mkdir(parents=True, exist_ok=True); dst.write_bytes(env.file.save())
    print(dst, src.stat().st_size >> 20, '->', dst.stat().st_size >> 20, 'MB', flush=True)


def warmup(obj):
    """retarget the game's GraphicsStateCollection (what its loading screen prepares) from WindowsPlayer/Direct3D11 to
    OSXPlayer/Metal: without one for this platform the game skips the step and shaders compile in the middle of play"""
    raw = bytes(obj.get_raw_data()); n, = struct.unpack_from('<I', raw); at = 4 + (n + 3 & ~3)
    version, device, platform = struct.unpack_from('<III', raw, at)   # Transfer 0xda2178: +0x21c, +0x214, +0x218
    if (device, platform) != (2, 2): return False
    obj.set_raw_data(raw[:at] + struct.pack('<III', version, 16, 1) + raw[at + 12:])
    return True


class Converter:
    def __init__(s, used=None, log=None):
        s.cache = {}; s.stats = Counter(); s.used = used; s.fail = Counter(); s.log = log; s.pairs = []

    def program(s, code_rec, params, common, kind):
        """one D3D11 program record -> Metal program record bytes"""
        g = blob.read_program(code_rec)
        at = g['code'].find(b'DXBC'); code = g['code'][at:]
        res = merged(params, common)
        key = (hashlib.sha256(code).hexdigest(), json.dumps(res, sort_keys=True, default=str))
        if key not in s.cache:
            try:
                text, bind, flags = translate(code, kind, res)
                s.cache[key] = (text, flags, None)
            except Unsupported as e:
                s.cache[key] = (None, None, str(e))
            except Exception as e:   # a translator crash is a failure of this program only
                s.cache[key] = (None, None, f'{type(e).__name__}: {e}')
        text, flags, why = s.cache[key]
        digest = key[0]
        if why:
            s.fail[why.split(':')[0][:60]] += 1; raise Unsupported(why)
        m = dict(g, type=METAL_VS if kind == 'vs' else METAL_FS, code=blob.metal_code(text, FUNC, flags))
        if kind == 'vs': m['channels'] = vertex_channels(g['channels'], dxbc.Shader(code).isgn)
        return blob.write_program(m), digest

    def shader(s, t, translate=None):
        """add platform 14 to one Shader typetree, in place; returns True when anything was added.
        translate: optional callable(commons, specs) -> results used for parallel runs; with None every program is
        translated in this process. specs are (common index, code record, params, kind) in original order."""
        if 4 not in t['platforms'] or 14 in t['platforms']: return False
        from census import segments, containers
        import copy
        import lz4.block
        pi = t['platforms'].index(4)
        segs = list(segments(t, pi)); recs = blob.records(segs[0])
        raw = lambda i: segs[recs[i][2]][recs[i][0]:recs[i][0] + recs[i][1]]
        out, index = [], {}
        def put(b):
            if b not in index: index[b] = len(out); out.append(b)
            return index[b]
        commons, common_ids, specs, meta, groups = [], {}, [], [], {}
        name = t['m_ParsedForm']['m_Name']
        for si, ss in enumerate(t['m_ParsedForm']['m_SubShaders']):
            for pi_, ps in enumerate(ss['m_Passes']):
                for stage, prog in ps.items():
                    if not stage.startswith('prog') or not isinstance(prog, dict) or 'm_PlayerSubPrograms' not in prog: continue
                    if prog['m_SubPrograms']: s.stats['legacy subprogram list'] += 1
                    stage_common(prog, lambda i: blob.read_params(raw(i)))
                    common = copy.deepcopy(prog['m_CommonParameters'])   # snapshot before _d3d_slot/_d3d_cb are removed
                    ck = id(common)
                    if ck not in common_ids:
                        common_ids[ck] = len(commons); commons.append(common)
                    ci = common_ids[ck]
                    for grp, pbi in zip(prog['m_PlayerSubPrograms'], prog['m_ParameterBlobIndices']):
                        gid = id(grp)
                        if gid not in groups: groups[gid] = (grp, pbi, [], [])
                        for e, pb in zip(grp, pbi):
                            ty = e['m_GpuProgramType']
                            if ty not in D3D_VS + D3D_PS:
                                if 19 <= ty <= 22: s.stats['d3d11 geometry/tessellation'] += 1
                                continue
                            kind = 'vs' if ty in D3D_VS else 'ps'
                            s.stats['d3d11 ' + kind] += 1
                            specs.append((ci, raw(e['m_BlobIndex']), blob.read_params(raw(pb)), kind))
                            meta.append((gid, e, pb))
                    for k in ('_d3d_slot', '_d3d_cb'): prog['m_CommonParameters'].pop(k, None)
        if not specs: return False
        if translate is None:
            results = []
            for ci, code_rec, params, kind in specs:
                common = commons[ci]
                try:
                    rec, digest = s.program(code_rec, params, common, kind)
                    results.append((rec, digest, metal_params(params, merged(params, common)), None))
                except Unsupported as e:
                    results.append((None, None, None, str(e)))
                except Exception as e:
                    results.append((None, None, None, f'{type(e).__name__}: {e}'))
        else:
            results = translate(commons, specs)
        for (ci, code_rec, params, kind), (gid, e, pb), (rec, digest, mp, why) in zip(specs, meta, results):
            if why is not None:
                if translate is not None: s.fail[why.split(':')[0][:60]] += 1
                s.stats['failed ' + kind] += 1; continue
            s.stats['metal ' + kind] += 1
            grp, pbi, new, newp = groups[gid]
            ne = dict(e); ne['m_GpuProgramType'] = METAL_VS if kind == 'vs' else METAL_FS
            ne['m_BlobIndex'] = put(rec); new.append(ne); newp.append(put(mp))
            if s.used is not None and fnv(next(containers(code_rec))[0]) in s.used:
                s.stats['used ' + kind + ' converted'] += 1
        for grp, pbi, new, newp in groups.values():
            grp.extend(new); pbi.extend(newp)
        if not out: return False
        replace_blob(t, out)
        return True

    def compute(s, t):
        """add a Metal (renderer 16) copy of every D3D11 (renderer 2) variant of one ComputeShader, in place"""
        rs = [v['targetRenderer'] for v in t['variants']]
        if 2 not in rs or 16 in rs: return False
        import copy
        added = []
        for v in t['variants']:
            if v['targetRenderer'] != 2: continue
            nv = copy.deepcopy(v); nv['targetRenderer'] = 16; ok = True
            for k in nv['kernels']:
                for u in k['uniqueVariants']:
                    s.stats['d3d11 cs'] += 1
                    code = bytes(u['code']); key = hashlib.sha256(code).hexdigest()
                    try:
                        if key not in s.cache: s.cache[key] = translate_compute(code, u)
                        text, points, threads = s.cache[key]
                    except Unsupported as e:
                        s.cache[key] = None; s.fail['cs ' + str(e)[:60]] += 1; ok = False; continue
                    except Exception as e:
                        s.fail['cs ' + type(e).__name__] += 1; ok = False; continue
                    if s.cache[key] is None: ok = False; continue
                    for b in u['inBuffers']: b['bindPoint'] = points['inBuffers'][b['bindPoint']]
                    for b in u['outBuffers']:
                        b['bindPoint'] = (points['outBuffers'] if b['texDimension'] == -1 else points['outTextures'])[b['bindPoint']]
                    new = compute_code(text, threads)
                    u['code'] = list(new) if isinstance(u['code'], list) else new
                    s.stats['metal cs'] += 1
            if ok: added.append(nv)
            else: s.stats['compute variants left out'] += 1
        t['variants'].extend(added)
        return bool(added)


def learned(path):
    """FNV-1a 64 of each DXBC the native port actually created (its learn folder names them kind_<fnv>)"""
    return {int(f.split('_')[1].split('.')[0], 16) for f in os.listdir(path) if f.endswith('.dxbc')}


_WORKER = None
CHUNK_JOBS = 64   # programs per worker task: the stage's common parameters are pickled once per chunk, not per program


def _worker_init(used_path):
    global _WORKER
    _WORKER = Converter(learned(used_path) if used_path else None)


def _chunk_worker(task):
    """Translate a chunk of programs that share one stage's common parameters; returns [(index, result or error)]."""
    common, items = task
    out = []
    for idx, code_rec, params, kind in items:
        try:
            rec, digest = _WORKER.program(code_rec, params, common, kind)
            out.append((idx, (rec, digest, metal_params(params, merged(params, common)), None)))
        except Unsupported as e:
            out.append((idx, (None, None, None, str(e))))
        except Exception as e:
            out.append((idx, (None, None, None, f'{type(e).__name__}: {e}')))
    return out


def convert(data, out, used=None, files=None, jobs=1):
    import UnityPy
    from census import input_files
    used_path = str(used) if used else None
    conv = Converter(learned(used) if used else None)
    out.mkdir(parents=True, exist_ok=True)
    report = {}
    pool = None
    if jobs > 1:
        # Translation is pure Python and CPU-bound: one process per core turns the big asset from ~1 h into minutes.
        # Programs of one Shader are translated in worker chunks and applied in their original order, so --jobs N
        # gives byte-identical output to --jobs 1.
        pool = concurrent.futures.ProcessPoolExecutor(
            max_workers=jobs, mp_context=multiprocessing.get_context('spawn'),
            initializer=_worker_init, initargs=(used_path,))

        def translate(commons, specs):
            buckets = {}
            for idx, (ci, code_rec, params, kind) in enumerate(specs):
                buckets.setdefault(ci, []).append((idx, code_rec, params, kind))
            chunks = []
            for ci, items in buckets.items():
                for s in range(0, len(items), CHUNK_JOBS):
                    chunks.append((commons[ci], items[s:s + CHUNK_JOBS]))
            results = [None] * len(specs)
            for done in pool.map(_chunk_worker, chunks, chunksize=1):
                for idx, r in done: results[idx] = r
            return results
    try:
        for path in input_files(data):
            rel = path.relative_to(data)
            if files and str(rel) not in files: continue
            env = UnityPy.load(str(path)); changed = 0
            for obj in env.objects:
                if obj.class_id == 55640938: changed += warmup(obj)   # GraphicsStateCollection
                if obj.type.name not in ('Shader', 'ComputeShader'): continue
                t = obj.read_typetree()
                if obj.type.name == 'Shader':
                    ok = conv.shader(t, translate) if pool is not None else conv.shader(t)
                else:
                    ok = conv.compute(t)
                if ok:
                    obj.save_typetree(t); changed += 1
            report[str(rel)] = changed
            if changed:
                dst = out / rel; dst.parent.mkdir(parents=True, exist_ok=True)
                data_bytes = env.file.save()
                dst.write_bytes(data_bytes)
            print(rel, changed, dict(conv.stats), flush=True)
    finally:
        if pool is not None: pool.shutdown()
    return conv, report


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd', required=True)
    c = sub.add_parser('convert'); c.add_argument('data', type=Path); c.add_argument('out', type=Path)
    c.add_argument('--used', type=Path); c.add_argument('--files', nargs='*')
    c.add_argument('--jobs', type=int, default=1, help='worker processes (default 1; 8 turns the big asset from ~1 h to minutes)')
    m = sub.add_parser('slim'); m.add_argument('src', type=Path); m.add_argument('dst', type=Path)
    o = sub.add_parser('one'); o.add_argument('dxbc', type=Path); o.add_argument('out', type=Path)
    a = ap.parse_args()
    if a.cmd == 'slim': slim(a.src, a.dst)
    elif a.cmd == 'one':
        b = a.dxbc.read_bytes(); kind = dxbc.Shader(b).kind
        text, bind, flags = translate(b, kind, dict(cbs={}, common_cbs={}, tex={}, bufs=set(), common_bufs=set(), common_buf_slot={}, uavs=set(), inline={}))
        a.out.write_text(text)
    else:
        conv, report = convert(a.data, a.out, a.used, a.files, a.jobs)
        summary = dict(stats=dict(conv.stats), failures=dict(conv.fail.most_common()), files=report)
        (a.out.parent / 'convert-report.json').write_text(json.dumps(summary, indent=1))
        print(json.dumps(summary['stats']), json.dumps(summary['failures'])[:2000])
