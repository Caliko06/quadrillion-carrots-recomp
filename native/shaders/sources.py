"""Every distinct Metal source text of the converted assets, with the key the player's shader cache uses.

  sources.py <converted assets folder> <out.pack>      (run with build/shaders/venv/bin/python)

pack: records {sha256[16], u32 length, u32 version, u32 fast, u32 invariant, text}. compile.m turns it into libraries.bin."""
import hashlib, struct, sys
from pathlib import Path
import UnityPy
import blob
from census import segments

def texts(rec):
    at = rec.find(struct.pack('<I', blob.METAL_MAGIC))
    if at < 0: return
    end = rec.find(b'#include <metal_stdlib>', at)
    if end < 0: return
    stop = rec.find(b'\0', end); yield struct.unpack_from('<I', rec, at + 0x24)[0], rec[end:stop if stop > 0 else len(rec)]

def all_sources(folder):
    seen = {}
    for path in sorted(Path(folder).rglob('*')):
        if not path.is_file(): continue
        for obj in UnityPy.load(str(path)).objects:
            if obj.type.name != 'Shader': continue
            t = obj.read_typetree()
            if 14 not in t['platforms']: continue
            segs = list(segments(t, t['platforms'].index(14))); n = 0
            for o, size, c in blob.records(segs[0]):
                for flags, src in texts(segs[c][o:o + size]): seen.setdefault((flags, src), t['m_ParsedForm']['m_Name']); n += 1
            print(path.name, t['m_ParsedForm']['m_Name'], n, len(seen), file=sys.stderr)
    return seen

if __name__ == '__main__':
    import pickle
    pickle.dump(all_sources(sys.argv[1]), open(sys.argv[2], 'wb'))
