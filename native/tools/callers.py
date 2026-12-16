"""Who calls a method in the original GameAssembly.dll.  python3 -I native/tools/callers.py <rva|regex>...  (direct calls and tail jumps; needs methods.txt)"""
import re,sys,struct,bisect,os
H=os.path.dirname(os.path.abspath(__file__))+'/../..'; N={}
for l in open(H+'/build/macplayer/methods.txt'):
    a,_,n=l.rstrip('\n').partition(' ')
    if a and int(a,16): N.setdefault(int(a,16),[]).append(n)
U=sorted(N); p=open(H+'/game/GameAssembly.dll','rb').read(); e=struct.unpack_from('<I',p,0x3c)[0]; opt=struct.unpack_from('<H',p,e+20)[0]
T={}
for q in sys.argv[1:]:
    for a in ([int(q,16)] if re.fullmatch('[0-9a-f]{6,}',q) else [a for a in U if any(re.search(q,n) for n in N[a])]): T[a]=[]
for k in range(struct.unpack_from('<H',p,e+6)[0]):
    _,vs,va,rs,off,_,_,_,fl=struct.unpack_from('<8sIIIIIIII',p,e+24+opt+40*k)[:9]
    if not struct.unpack_from('<I',p,e+24+opt+40*k+36)[0]&0x20: continue
    for m in re.finditer(b'[\xe8\xe9](?=....)',p[off:off+rs],re.S):
        i=m.start(); t=va+i+5+struct.unpack_from('<i',p,off+i+1)[0]
        if t in T: T[t].append(U[bisect.bisect_right(U,va+i)-1])
for t,c in T.items():
    print('==',hex(t),N[t][0] if t in N else '')
    for a in dict.fromkeys(c): print('   ',hex(a),N[a][0][:150])
