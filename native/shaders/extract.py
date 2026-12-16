"""Read converted Shader assets back and write what the Metal harness needs to rebuild every program the way the
player would: the Metal payload bytes of each record, vertex/fragment pairs per pass, and the bindings the
serialized parameters promise (parameter block + pass-wide common parameters).

  extract.py <converted asset>... --out <dir> [--used <learn dir>]
"""
import argparse, hashlib, json, os, struct, sys
from pathlib import Path
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import blob
from census import segments, containers
from macmetal import merged, buffer_plan, fnv, learned, METAL_VS, METAL_FS, D3D_VS, D3D_PS


def expect(params, common):
    res = merged(params, common)
    # params is the Metal block (buffer slots already Metal); pass-wide buffers keep their slot
    return dict(buffers=sorted(set(res['cbs']) | res['bufs'] | res['common_bufs']),   # Metal block: slots already Metal
                textures={str(k): v['dim'] for k, v in res['tex'].items()},
                samplers=sorted({t['sampler'][1] for t in params['textures'] if t['sampler'][1] != 0xffffffff} |
                                {t['m_SamplerBinding']['m_Slot'] for t in common.get('m_TextureParams', []) if t['m_SamplerBinding']['m_Slot'] != 0xffffffff}),
                inline=sorted(res['inline']))


def main():
    ap = argparse.ArgumentParser(); ap.add_argument('assets', nargs='+', type=Path); ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--used', type=Path); a = ap.parse_args()
    import UnityPy
    used = learned(a.used) if a.used else set()
    (a.out / 'payload').mkdir(parents=True, exist_ok=True)
    items, progs = [], {}
    for path in a.assets:
        env = UnityPy.load(str(path))
        for obj in env.objects:
            if obj.type.name == 'ComputeShader':
                t = obj.read_typetree()
                for v in t['variants']:
                    if v['targetRenderer'] != 16: continue
                    for k in v['kernels']:
                        for u in k['uniqueVariants']:
                            pay = bytes(u['code']); h = hashlib.sha256(pay).hexdigest()[:20]
                            if h not in progs: (a.out / 'payload' / h).write_bytes(pay); progs[h] = 1
                            items.append(dict(shader=t['m_Name'] + '/' + k['name'], subshader=0, passno=0, kw=[], used=True, fs=None,
                                compute=dict(payload=h, threads=u['threadGroupSize'], expect=dict(
                                    buffers=sorted({c['bindPoint'] for c in u['cbs']} | {b['bindPoint'] for b in u['inBuffers']} |
                                                   {b['bindPoint'] for b in u['outBuffers'] if b['texDimension'] == -1}),
                                    textures={str(x['bindPoint']): x['texDimension'] for x in u['textures'] + [b for b in u['outBuffers'] if b['texDimension'] != -1]},
                                    samplers=sorted({x['samplerBindPoint'] for x in u['textures'] if x['samplerBindPoint'] >= 0}),
                                    inline=sorted({s['bindPoint'] for s in u['builtinSamplers']})))))
                continue
            if obj.type.name != 'Shader': continue
            t = obj.read_typetree()
            if 14 not in t['platforms'] or 4 not in t['platforms']: continue
            name = t['m_ParsedForm']['m_Name']
            mseg = list(segments(t, t['platforms'].index(14))); mrec = blob.records(mseg[0])
            dseg = list(segments(t, t['platforms'].index(4))); drec = blob.records(dseg[0])
            mraw = lambda i: mseg[mrec[i][2]][mrec[i][0]:mrec[i][0] + mrec[i][1]]
            draw = lambda i: dseg[drec[i][2]][drec[i][0]:drec[i][0] + drec[i][1]]
            for si, ss in enumerate(t['m_ParsedForm']['m_SubShaders']):
                for pi, ps in enumerate(ss['m_Passes']):
                    stages = {}
                    for stage in ('progVertex', 'progFragment'):
                        prog = ps[stage]; lst = []
                        for grp, pbi in zip(prog['m_PlayerSubPrograms'], prog['m_ParameterBlobIndices']):
                            d3d = {}
                            for e, pb in zip(grp, pbi):
                                kw = tuple(sorted(e['m_KeywordIndices']))
                                if e['m_GpuProgramType'] in D3D_VS + D3D_PS:
                                    code = blob.read_program(draw(e['m_BlobIndex']))['code']
                                    d3d[kw] = fnv(next(containers(code))[0]) in used
                                if e['m_GpuProgramType'] not in (METAL_VS, METAL_FS): continue
                                g = blob.read_program(mraw(e['m_BlobIndex']))
                                pay = g['code']; h = hashlib.sha256(pay).hexdigest()[:20]
                                if h not in progs:
                                    (a.out / 'payload' / h).write_bytes(pay); progs[h] = 1
                                lst.append(dict(kw=kw, payload=h, channels=g['channels'],
                                                expect=expect(blob.read_params(mraw(pb)), prog['m_CommonParameters'])))
                            for x in lst:
                                if 'used' not in x: x['used'] = d3d.get(x['kw'], False)
                        stages[stage] = lst
                    for f in stages['progFragment']:
                        vs = max(stages['progVertex'], key=lambda v: (set(v['kw']) <= set(f['kw']), len(set(v['kw']) & set(f['kw']))), default=None)
                        if vs is None: continue
                        items.append(dict(shader=name, subshader=si, passno=pi, kw=list(f['kw']), vs=vs, fs=f,
                                          used=bool(f['used'] and vs['used'])))
                    for v in stages['progVertex']:
                        items.append(dict(shader=name, subshader=si, passno=pi, kw=list(v['kw']), vs=v, fs=None, used=v['used']))
    (a.out / 'manifest.json').write_text(json.dumps(dict(items=items)))
    print('items', len(items), 'pairs', sum(i['fs'] is not None for i in items), 'payloads', len(progs),
          'used pairs', sum(i['used'] and i['fs'] is not None for i in items))


if __name__ == '__main__':
    main()
