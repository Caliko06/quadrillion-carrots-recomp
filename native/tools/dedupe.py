#!/usr/bin/env python3
"""Shards of one module compiled on two Macs can be cut a few blocks apart (lift_a64.py's sweep counted 3248281 blocks on
one and 3248267 on the other), so a block at a seam is defined twice and the link stops. Keep the first copy of each and
make the others private to their object.  dedupe.py <pre folder> [module, m5]"""
import collections, pathlib, subprocess, sys, tempfile
pre = pathlib.Path(sys.argv[1]); mod = sys.argv[2] if len(sys.argv) > 2 else 'm5'
objs = sorted(pre.glob(f'src_{mod}_a64_{mod}a_*.c.o')); where = collections.defaultdict(list)
for o in objs:
    for s in subprocess.run(['nm', '-gUj', o], capture_output=True, text=True, check=True).stdout.split():
        if s.startswith(f'_{mod}a_B'): where[s].append(o)
drop = collections.defaultdict(list)
for s, os_ in where.items():
    for o in os_[1:]: drop[o].append(s)
for o, names in drop.items():
    with tempfile.NamedTemporaryFile('w', suffix='.txt') as f:
        f.write('\n'.join(names) + '\n'); f.flush()
        subprocess.run(['nmedit', '-R', f.name, o, '-o', str(o) + '.new'], check=True)
    pathlib.Path(str(o) + '.new').replace(o); print(o.name, 'made private:', *names)
print(len(where), 'blocks in', len(objs), 'objects,', sum(map(len, drop.values())), 'duplicates')
