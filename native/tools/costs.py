"""Results of probe.m's experiments: python3 costs.py <probe.tsv>: GPU ms each pipeline costs (frames without it vs with it), and the delay sweep"""
import sys
from statistics import median,mean
from collections import defaultdict
X=defaultdict(lambda:([],[]));S={};W={};C={};G={};P={}
for l in open(sys.argv[1],errors='replace'):
    f=l.rstrip('\n').split('\t')
    if f[0]=='X' and len(f)==4: X[f[1]][int(f[2])].append(float(f[3]))
    elif f[0]=='S' and len(f)>=8: S[f[1]]=f[4:]
    elif f[0]=='W': W[int(f[1])]=int(f[2])
    elif f[0]=='C' and len(f)==6: C[int(f[1])]=tuple(map(float,f[2:]))
    elif f[0]=='G' and len(f)==7: G.setdefault(int(f[1]),[]).append(tuple(map(float,f[2:])))
    elif f[0]=='P' and len(f)==4: P[int(f[1])]=float(f[2])
R=[(median(a)-median(b),median(a),k) for k,(a,b) in X.items() if len(a)>6 and len(b)>6]
tot=0
for d,a,k in sorted(R,reverse=True)[:45]:
    if d>.04: print(f'{d:6.2f} ms of {a:5.1f}',*S.get(k,[k]))
for d in sorted(set(W.values())):
    K=[k for k in W if W[k]==d and k in P and P[k]>0 and k in C and k in G]
    if not K: continue
    n=lambda k:round((P[k]-C[k][0])*60)
    print(f'start +{d} ms: frames {len(K)}, GPU end after callback p50 {median((max(g[3] for g in G[k])-C[k][0])*1e3 for k in K):.1f}, on glass after 2/3/4+ refreshes:',*[sum(n(k)==j if j<4 else n(k)>=4 for k in K) for j in (2,3,4)])
