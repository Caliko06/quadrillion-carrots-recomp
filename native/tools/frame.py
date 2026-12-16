"""One sampled frame of a passprof file as a timeline: python3 frame.py <passprof.tsv> [frame]"""
import sys,re
from collections import defaultdict
F=defaultdict(list)
for l in open(sys.argv[1],errors='replace'):
    f=l.rstrip('\n').split('\t')
    if f[0]=='E' and len(f)>=14: F[int(f[1])].append((int(f[2]),int(f[3]),f[4],*map(float,f[5:9]),f[13],len(f[12].split(',')),int(f[9])))
k=int(sys.argv[2]) if len(sys.argv)>2 else sorted(F)[-20]
P=sorted(F[k]); t0=min(x for p in P for x in p[3:7] if x>0)
for cb,e,kind,vs,ve,fs,fe,d,n,dr in P:
    q=lambda a:f'{(a-t0)/1000:7.2f}' if a>0 else '      -'
    print(cb,f'{e:3}',kind[:4],q(vs),q(ve),q(fs),q(fe),f'{(fe-fs)/1000:6.2f}',n,re.sub(r':0x[0-9a-f]+/',':',d)[:120])
