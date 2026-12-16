"""Latency budget from a probe.tsv (probe.m): callback -> update end -> commit -> GPU -> glass, all in ms after the display link callback"""
import sys
from statistics import median
C={};G={};P={}
for l in open(sys.argv[1],errors='replace'):
    f=l.rstrip('\n').split('\t')
    if f[0]=='C' and len(f)==6: C[int(f[1])]=tuple(map(float,f[2:]))
    elif f[0]=='G' and len(f)==7: G.setdefault(int(f[1]),[]).append(tuple(map(float,f[2:])))
    elif f[0]=='P' and len(f)==4: P[int(f[1])]=(float(f[2]),float(f[3]))
lo=int(sys.argv[2]) if len(sys.argv)>2 else 600
def q(v,p): v=sorted(v); return v[min(len(v)-1,int(p*len(v)))] if v else float('nan')
def show(n,v): print(f'{n:34} n={len(v):5} p5 {q(v,.05):7.2f} p50 {q(v,.5):7.2f} p95 {q(v,.95):7.2f} p99 {q(v,.99):7.2f} max {max(v):8.2f}')
K=[k for k in sorted(C) if k>=lo and k in P and k in G and P[k][0]>0]
show('callback interval',[(C[k][0]-C[k-1][0])*1e3 for k in K if k-1 in C])
show('UpdatePlayer (main thread)',[C[k][3] for k in K])
show('target timestamp - callback',[(C[k][1]-C[k][0])*1e3 for k in K])
show('target presentation - callback',[(C[k][2]-C[k][0])*1e3 for k in K])
show('last commit - callback',[(max(g[0] for g in G[k])-C[k][0])*1e3 for k in K])
show('GPU start - callback',[(min(g[2] for g in G[k])-C[k][0])*1e3 for k in K])
show('GPU end - callback',[(max(g[3] for g in G[k])-C[k][0])*1e3 for k in K])
show('GPU span',[(max(g[3] for g in G[k])-min(g[2] for g in G[k]))*1e3 for k in K])
show('presented - callback',[(P[k][0]-C[k][0])*1e3 for k in K])
show('presented - GPU end',[(P[k][0]-max(g[3] for g in G[k]))*1e3 for k in K])
show('presented - target presentation',[(P[k][0]-C[k][2])*1e3 for k in K])
show('presented interval',[(P[k][0]-P[k-1][0])*1e3 for k in K if k-1 in P and P[k-1][0]>0])
bad=[k for k in K if k-1 in P and P[k-1][0]>0 and P[k][0]-P[k-1][0]>.025]
print('late frames:',[(k,round((P[k][0]-P[k-1][0])*1e3),'upd',round(C[k][3],1),'gpu',round((max(g[3] for g in G[k])-min(g[2] for g in G[k]))*1e3,1)) for k in bad][:20])
