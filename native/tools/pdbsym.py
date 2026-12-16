"""UnityPlayer.sym ("rva_hex name" per line) from Unity's public symbol PDB.
usage: python3 -I -B native/tools/pdbsym.py <llvm-pdbutil --publics dump> <UnityPlayer.dll> <out.sym>"""
import re, struct, sys, subprocess
p=open(sys.argv[2],'rb').read()
e=struct.unpack_from('<I',p,0x3c)[0]; nsec=struct.unpack_from('<H',p,e+6)[0]; optsz=struct.unpack_from('<H',p,e+20)[0]
secs=[struct.unpack_from('<8sIIII',p,e+24+optsz+40*i) for i in range(nsec)]
L=open(sys.argv[1]).read().split('\n'); syms=[]
for i,l in enumerate(L):
    m=re.search(r'S_PUB32 \[size = \d+\] `(.*)`$', l)
    if not m: continue
    a=re.search(r'addr = (\d+):(\d+)', L[i+1]); seg,off=int(a[1]),int(a[2])
    if 1<=seg<=len(secs): syms.append((secs[seg-1][2]+off, m[1]))
syms.sort()
und=subprocess.run(['llvm-undname'], input='\n'.join(n for _,n in syms), capture_output=True, text=True).stdout.split('\n\n')
names=[]
for (rva,n),block in zip(syms,und):
    lines=[x for x in block.strip().split('\n')]
    d=lines[-1] if n.startswith('?') and len(lines)>1 else n
    d=re.sub(r'\b(class|struct|enum|union) |__cdecl |__thiscall |__ptr64|public: |private: |protected: |static |virtual ','',d)
    names.append(f'{rva:x} {d}')
open(sys.argv[3],'w').write('\n'.join(names)+'\n'); print(len(names),'symbols')
