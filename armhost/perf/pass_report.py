"""Per-pass GPU table from a passprof.tsv. usage: pass_report.py <file> [first_frame] [last_frame]

Stages of different passes overlap on a tile GPU, so per-pass times do not add up to the frame.
`busy` is the union of every stage interval of a sampled frame and is the figure to compare across runs.
"""
import re
import sys
from collections import defaultdict
from statistics import median

path = sys.argv[1]
lo = int(sys.argv[2]) if len(sys.argv) > 2 else 0
hi = int(sys.argv[3]) if len(sys.argv) > 3 else 1 << 30
frames, when, pipelines, libs = defaultdict(list), {}, {}, []
for line in open(path, errors="replace"):
    f = line.rstrip("\n").split("\t")
    try:
        if f[0] == "E" and len(f) >= 14:
            frames[int(f[1])].append((int(f[2]), int(f[3]), f[4], *map(float, f[5:9]), *map(int, f[9:12]), f[12], f[13]))
        elif f[0] == "F":
            when[int(f[1])] = float(f[2])
        elif f[0] == "S":
            pipelines[f[1]] = (float(f[2]), float(f[3]), f[4:])
        elif f[0] == "L":
            libs.append((float(f[1]), float(f[2])))
    except (ValueError, IndexError):
        continue


def union(spans):
    total, end = 0.0, -1.0
    for s, e in sorted(spans):
        if e > end:
            total += e - max(s, end)
            end = e
    return total


def shape(desc):
    """Attachment layout without the texture address, so the same pass matches across frames."""
    return re.sub(r":0x[0-9a-f]+/", ":", desc)


busy, rows = [], defaultdict(list)
for n, passes in sorted(frames.items()):
    if not lo <= n <= hi:
        continue
    spans, seen = [], defaultdict(int)
    for cb, enc, kind, vs, ve, fs, fe, draws, inst, verts, psos, desc in sorted(passes):
        v = (ve - vs) / 1000 if vs > 0 and ve > vs else 0.0
        p = (fe - fs) / 1000 if fs > 0 and fe > fs else 0.0
        if v:
            spans.append((vs, ve))
        if p:
            spans.append((fs, fe))
        key = (kind, shape(desc))
        rows[(*key, seen[key])].append((v, p, draws, inst, verts, (cb, enc)))
        seen[key] += 1
    busy.append((n, union(spans) / 1000, len(passes)))
if not busy:
    sys.exit("no sampled frames in range")
b = sorted(x[1] for x in busy)
print(f"sampled frames={len(busy)} gpu busy ms p50={median(b):.1f} max={b[-1]:.1f} passes/frame p50={median(x[2] for x in busy):.0f}")
print(f"{'frag':>6} {'vert':>6} {'seen':>5} {'draws':>6} {'inst':>7} {'verts':>9}  pass")
for (kind, desc, nth), v in sorted(rows.items(), key=lambda r: -sum(x[0] + x[1] for x in r[1]))[:40]:
    m = [median(x[i] for x in v) for i in range(5)]
    print(f"{m[1]:6.2f} {m[0]:6.2f} {len(v):5d} {m[2]:6.0f} {m[3]:7.0f} {m[4]:9.0f}  {kind}#{nth} {desc[:230]}")
t0 = min(when.values()) if when else 0
ms = [p[0] for p in pipelines.values()]
print(f"pipelines={len(ms)} blocking create ms total={sum(ms):.0f} max={max(ms, default=0):.0f}; libraries={len(libs)} ms total={sum(x[0] for x in libs):.0f}")
gaps = sorted(((when[n] - when[n - 1]) * 1000, when[n] - t0, n) for n in when if n - 1 in when)[::-1][:8]
for gap, t, n in gaps:
    a, z = when[n - 1], when[n]
    inside = [p[0] for p in pipelines.values() if a <= p[1] <= z]
    print(f"gap {gap:5.0f} ms at t={t:6.1f}s frame {n}: {len(inside)} pipelines created ({sum(inside):.0f} ms), "
          f"{sum(a <= x[1] <= z for x in libs)} libraries")
