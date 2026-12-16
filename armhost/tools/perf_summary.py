"""Frame-time summary of a testrun. usage: perf_summary.py <rundir> <window_uptime_s>"""
import sys

run, t0 = sys.argv[1], float(sys.argv[2])
frames, gpu = [], []
for line in open(f"{run}/perf.log", errors="replace"):
    f = line.split()
    if len(f) != 3:
        continue
    a, b = float(f[1]), float(f[2])
    (frames if f[0] == "P" else gpu).append((a, b))
frames.sort()
gpu.sort()
shown = [(cpu, at or cpu) for cpu, at in frames]
if len(shown) < 2:
    print("no frames captured: see perf.log")
    sys.exit()

busy = []  # union of the GPU intervals
for start, end in gpu:
    if busy and start <= busy[-1][1]:
        busy[-1][1] = max(busy[-1][1], end)
    else:
        busy.append([start, end])

i, rows = 0, []  # rows: (seconds after window, interval ms, GPU busy ms inside that interval)
for (c0, p0), (c1, p1) in zip(shown, shown[1:]):
    while i < len(busy) and busy[i][1] <= c0:
        i += 1
    total, k = 0.0, i
    while k < len(busy) and busy[k][0] < c1:
        total += max(0.0, min(busy[k][1], c1) - max(busy[k][0], c0))
        k += 1
    rows.append((c1 - t0, (p1 - p0) * 1000, total * 1000))


def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(q * len(xs)))]


def report(name, part):
    if not part:
        return
    ms, g = [r[1] for r in part], [r[2] for r in part]
    print(f"{name}: frames={len(part)} fps={1000 * len(part) / max(sum(ms), 1e-9):.1f} "
          f"ms p50={pct(ms, .5):.1f} p95={pct(ms, .95):.1f} p99={pct(ms, .99):.1f} max={max(ms):.0f} "
          f"| >18ms={sum(x > 18 for x in ms)} >34ms={sum(x > 34 for x in ms)} >100ms={sum(x > 100 for x in ms)} "
          f"| gpu ms p50={pct(g, .5):.1f} p95={pct(g, .95):.1f}")


report("all", rows)
lo = 0
while rows and lo <= rows[-1][0]:
    report(f"t={lo}-{lo + 20}s", [r for r in rows if lo <= r[0] < lo + 20])
    lo += 20
print("worst (s, frame ms, gpu ms):", [(round(t), round(m), round(g)) for t, m, g in sorted(rows, key=lambda r: -r[1])[:8]])
