"""Disassemble methods of the game (original x64 code) with the names of what they call.  python3 -I native/tools/gamedis.py <rva|regex>...  (needs methods.txt, see methods.py)"""
import re,subprocess,sys,bisect,struct,os
H=os.path.dirname(os.path.abspath(__file__))+'/../..'; D=H+'/game/GameAssembly.dll'; B=0x180000000; N={}
for l in open(H+'/build/macplayer/methods.txt'):
    a,_,n=l.rstrip('\n').partition(' ')
    if a and int(a,16): N.setdefault(int(a,16),[]).append(n)
U=sorted(N); p=open(D,'rb').read(); e=struct.unpack_from('<I',p,0x3c)[0]; opt=struct.unpack_from('<H',p,e+20)[0]
sec=[struct.unpack_from('<8sIIII',p,e+24+opt+40*i) for i in range(struct.unpack_from('<H',p,e+6)[0])]
def rd(r,n):
    for _,vs,va,rs,off in sec:
        if va<=r<va+rs: return p[off+r-va:off+r-va+n]
for q in sys.argv[1:]:
    t=[int(q,16)] if re.fullmatch('[0-9a-f]{6,}',q) else [a for a in U if any(re.search(q,n) for n in N[a])][:6]
    for a in t:
        end=U[bisect.bisect_right(U,a)]; print('==',hex(a),N.get(a,[''])[0])
        o=subprocess.run(['/opt/homebrew/opt/llvm/bin/llvm-objdump','-d','--no-show-raw-insn','--x86-asm-syntax=intel',f'--start-address={B+a}',f'--stop-address={B+min(end,a+0x3000)}',D],capture_output=True,text=True).stdout
        for l in o.split('\n'):
            m=re.match(r'\s*([0-9a-f]+):\s*(.*)',l)
            if not m or m[2].startswith('int3'): continue
            x=re.sub(r'\s+',' ',m[2]); x=re.sub(r' <.*','',x); c=''
            z=re.search(r'(call|jmp|lea).*0x18([0-9a-f]{7})\b',x)
            if z and int(z[2],16) in N: n=N[int(z[2],16)]; c=' ; '+n[0][:110]+(f' (+{len(n)-1})' if len(n)>1 else '')
            i=re.search(r'# 0x18([0-9a-f]{7})',l)
            if i and re.search(r'(ss|sd|ps) ',x):
                d=rd(int(i[1],16),16); c+=' ; '+' '.join('%.6g'%f for f in struct.unpack('<4f',d)) if d else ''
            print(f'{int(m[1],16)-B:07x} {x}{c}')
