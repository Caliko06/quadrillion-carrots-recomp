#!/usr/bin/env python3
"""Convert a game update's shaders from the previous build's: a shader whose bytes did not change is copied from the
old converted assets (macmetal.py gives the same bytes again: 72 of 72 checked), the rest are translated on every core.
    update.py <old game data> <old converted data> <new game data> <out> [--files name ...]"""
import argparse, hashlib, multiprocessing, sys, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import macmetal
from census import input_files

def job(j):
    key, code, kind, res = j
    try: text, _, flags = macmetal.translate(code, kind, res); return key, (text, flags, None)
    except macmetal.Unsupported as e: return key, (None, None, str(e))
    except Exception as e: return key, (None, None, f'{type(e).__name__}: {e}')

def fast_writer():
    """UnityPy writes a byte array one element at a time: minutes for the shaders of sharedassets0"""
    from UnityPy.helpers import TypeTreeHelper as T
    plain = T.write_value
    def write_value(value, node, writer, config):
        c = node.m_Children
        if isinstance(value, (list, bytes)) and node.m_Type not in T.FUNCTION_WRITE_MAP and c and c[0].m_Type == 'Array' and c[0].m_Children[1].m_Type in ('UInt8', 'char'):
            writer.write_int(len(value)); writer.write(bytes(value))
            if T.metaflag_is_aligned(node.m_MetaFlag) or T.metaflag_is_aligned(c[0].m_MetaFlag): writer.align_stream()
        else: plain(value, node, writer, config)
    T.write_value = write_value


def finish(i):
    o = todo[i]; t = o.read_typetree()
    if not (conv.shader if o.type.name == 'Shader' else conv.compute)(t): return i, None, conv.stats, conv.fail
    r = bytes(o.save_typetree(t)); s, f = conv.stats.copy(), conv.fail.copy(); conv.stats.clear(); conv.fail.clear()
    return i, r, s, f


def main():
    global todo, conv
    import UnityPy, copy, json
    fast_writer()
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for a in ('old', 'done', 'new', 'out'): ap.add_argument(a, type=Path)
    ap.add_argument('--files', nargs='*'); a = ap.parse_args()
    kinds = ('Shader', 'ComputeShader'); sha = lambda b: hashlib.sha256(bytes(b)).digest(); start = time.time()
    known, todo, envs = {}, [], []
    for path in input_files(a.old):
        rel = path.relative_to(a.old)
        if not (a.done / rel).exists(): continue
        was = {o.path_id: o for o in UnityPy.load(str(path)).objects if o.type.name in kinds}
        if not was: continue
        for o in UnityPy.load(str(a.done / rel)).objects:
            if o.path_id in was: known[sha(was[o.path_id].get_raw_data())] = bytes(o.get_raw_data())
    for path in input_files(a.new):
        rel = path.relative_to(a.new)
        if a.files and str(rel) not in a.files: continue
        env = UnityPy.load(str(path)); n = [0, 0]
        for o in env.objects:
            if o.class_id == 55640938: n[1] += bool(macmetal.warmup(o))
            if o.type.name not in kinds: continue
            k = sha(o.get_raw_data())
            if k in known: o.set_raw_data(known[k]); n[0] += 1
            else: todo.append(o); n[1] += 1
        if sum(n): envs.append((rel, env)); print(rel, n[0], 'copied,', n[1], 'to convert', flush=True)
    # a first pass that only collects the programs, then all of them in parallel, then the ordinary conversion from the cache
    jobs = {}; real = macmetal.translate; conv = macmetal.Converter()
    class Collect(dict):
        def __contains__(s, key): s.key = key; return False
    probe = macmetal.Converter(); probe.cache = Collect()
    def note(code, kind, res): jobs.setdefault(probe.cache.key, (probe.cache.key, bytes(code), kind, copy.deepcopy(res))); raise macmetal.Unsupported('collecting')
    macmetal.translate = note
    for o in todo:
        if o.type.name == 'Shader': probe.shader(o.read_typetree())
    macmetal.translate = real
    print(len(jobs), 'programs', f'{time.time()-start:.0f}s', flush=True)
    with multiprocessing.get_context('fork').Pool() as pool:
        for i, (key, r) in enumerate(pool.imap_unordered(job, sorted(jobs.values(), key=lambda j: -len(j[1])), 16)):
            conv.cache[key] = r
            if i % 2000 == 0: print(i, f'{time.time()-start:.0f}s', flush=True)
    with multiprocessing.get_context('fork').Pool() as pool:   # one shader each, from the cache
        for i, raw, stats, fail in pool.imap_unordered(finish, sorted(range(len(todo)), key=lambda i: -todo[i].byte_size)):
            if raw: todo[i].set_raw_data(raw)
            conv.stats += stats; conv.fail += fail; print('ready', todo[i].path_id, f'{time.time()-start:.0f}s', flush=True)
    for rel, env in envs:
        dst = a.out / rel; dst.parent.mkdir(parents=True, exist_ok=True); dst.write_bytes(env.file.save()); print('wrote', rel, dst.stat().st_size, flush=True)
    print(json.dumps(dict(conv.stats)), json.dumps(dict(conv.fail.most_common()))[:2000], f'{time.time()-start:.0f}s')
if __name__ == '__main__': main()
