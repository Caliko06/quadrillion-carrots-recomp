#!/bin/bash
# Disassemble functions of the original UnityPlayer.dll by name or rva, calls named. usage: native/tools/windis.sh <rva_hex|regex>
R="$(cd "$(dirname "$0")/../.." && pwd)"; S=$R/build/symbols/UnityPlayer.sym
CARROTS_ROOT="$R" python3 -I - "$1" <<'P'
import os,re,subprocess,sys,bisect,struct
R=os.environ['CARROTS_ROOT']; D=R+'/game/UnityPlayer.dll'
B=0x180000000; S=[]
for l in open(R+'/build/symbols/UnityPlayer.sym'):
    a,_,n=l.rstrip('\n').partition(' ')
    try: S.append((int(a,16),n))
    except ValueError: pass
A=[s[0] for s in S]; names={}
for a,n in S: names.setdefault(a,n)
q=sys.argv[1]
t=[int(q,16)] if re.fullmatch('[0-9a-f]{5,}',q) else [a for a,n in S if re.search(q,n)][:3]
p=open(D,'rb').read(); e=struct.unpack_from('<I',p,0x3c)[0]; opt=struct.unpack_from('<H',p,e+20)[0]; sec=[struct.unpack_from('<8sIIII',p,e+24+opt+40*i) for i in range(struct.unpack_from('<H',p,e+6)[0])]
def rd(r,n):
    for _,vs,va,rs,off in sec:
        if va<=r<va+rs: return p[off+r-va:off+r-va+n]
U=sorted(names)
for a in dict.fromkeys(t):
    end=U[bisect.bisect_right(U,a)]
    print('==',hex(a),names.get(a))
    o=subprocess.run(['/opt/homebrew/opt/llvm/bin/llvm-objdump','-d','--no-show-raw-insn','--x86-asm-syntax=intel',f'--start-address={B+a}',f'--stop-address={B+end}',D],capture_output=True,text=True).stdout
    for l in o.split('\n'):
        m=re.match(r'\s*([0-9a-f]+):\s*(.*)',l)
        if not m: continue
        x=re.sub(r'\s+',' ',m[2]); x=re.sub(r' <.*','',x)
        z=re.search(r'0x18([0-9a-f]{7})\b',x)
        c=''
        if z: c=' ; '+names.get(int(z[1],16),'')[:110]
        z=re.search(r'\[rip ([+-]) 0x([0-9a-f]+)\]',l)
        i=re.search(r'# 0x18([0-9a-f]{7})',l)
        if i:
            r=int(i[1],16); d=rd(r,8); c+=f' ; {names.get(r,hex(r))[:80]}'+(f' f={struct.unpack("<f",d[:4])[0]:.6g} d={struct.unpack("<d",d)[0]:.6g}' if d and 'ss' in x or d and 'sd' in x or d and 'ps' in x else '')
        print(f'{int(m[1],16)-B:07x} {x}{c}')
P
