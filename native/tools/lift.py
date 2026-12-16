#!/usr/bin/env python3
"""x86-64 (MSVC) -> C lifter for GameAssembly.dll. Identity memory model: guest pointers are host pointers;
the PE image may be loaded anywhere (g_img). Guest regs live in locals, spilled to Ctx at calls; clang kills dead flags."""
import struct, bisect, re, pefile
from capstone import *
from capstone.x86 import *
GP={}
for i,n in enumerate('a c d b'.split()):
    GP['r'+n+'x']=(i,8,0);GP['e'+n+'x']=(i,4,0);GP[n+'x']=(i,2,0);GP[n+'l']=(i,1,0);GP[n+'h']=(i,1,1)
for i,n in zip((4,5,6,7),('sp','bp','si','di')):
    GP['r'+n]=(i,8,0);GP['e'+n]=(i,4,0);GP[n]=(i,2,0);GP[n+'l']=(i,1,0)
for i in range(8,16):
    GP[f'r{i}']=(i,8,0);GP[f'r{i}d']=(i,4,0);GP[f'r{i}w']=(i,2,0);GP[f'r{i}b']=(i,1,0)
CC={'e':'zf','ne':'!zf','b':'cf','ae':'!cf','be':'(cf|zf)','a':'!(cf|zf)','l':'(sf!=of)','ge':'(sf==of)','le':'(zf|(sf!=of))','g':'!(zf|(sf!=of))','s':'sf','ns':'!sf','p':'pf','np':'!pf','o':'of','no':'!of'}
class Unsup(Exception): pass
class Image:
    def __init__(s,path):
        p=pefile.PE(path,fast_load=True); s.base=p.OPTIONAL_HEADER.ImageBase; s.img=bytes(p.get_memory_mapped_image())
        s.sections={x.Name.rstrip(b'\0').decode():(x.VirtualAddress,x.VirtualAddress+x.Misc_VirtualSize) for x in p.sections}
        d=p.OPTIONAL_HEADER.DATA_DIRECTORY[3]
        s.fn=[struct.unpack_from('<III',s.img,d.VirtualAddress+k) for k in range(0,d.Size,12)]
        s.st=[f[0] for f in s.fn]; s.chained=[s.img[f[2]]>>3&4 for f in s.fn]; s.md=Cs(CS_ARCH_X86,CS_MODE_64); s.md.detail=True
    def end(s,a):
        i=bisect.bisect(s.st,a)-1
        if i>=0 and s.fn[i][0]<=a<s.fn[i][1]:
            while i+1<len(s.fn) and s.chained[i+1] and s.fn[i+1][0]==s.fn[i][1]: i+=1
            return s.fn[i][1]
        return s.st[i+1] if i+1<len(s.st) else a+4096
class Fn:
    def __init__(s,im,rva):
        s.im=im; s.rva=rva; s.ins={}; s.leaders={rva}; s.calls=set(); s.ind=False; s.tables={}; s.noret=set()
        s.discover(); 
    def discover(s):
        e=s.im.end(s.rva); s.e=e; w=[s.rva]; img=s.im.img
        while w:
            a=w.pop(); prev=[]
            while a not in s.ins:
                if not s.rva<=a<e:
                    if prev and prev[-1].mnemonic=='call': s.noret.add(prev[-1].address); break
                    raise Unsup('fallthrough')
                k=next(s.im.md.disasm(img[a:a+16],a),None)
                if k is None: raise Unsup('decode')
                s.ins[a]=k; m=k.mnemonic; a=k.address+k.size; prev.append(k)
                if m in('ret','int3','ud2'): break
                if m=='jmp' or m[0]=='j':
                    o=k.operands[0]
                    if o.type==X86_OP_IMM:
                        if s.rva<=o.imm<e: s.leaders.add(o.imm); w.append(o.imm)
                    elif m=='jmp':
                        t=s.table(prev,e)
                        if t: s.tables[k.address]=t; s.leaders|=set(t); w+=t
                    if m=='jmp': break
                    s.leaders.add(a)
            else: s.leaders.add(a)
    def table(s,prev,e):
        img=s.im.img
        for k in reversed(prev[-12:]):
            if k.mnemonic=='mov' and k.operands[1].type==X86_OP_MEM and k.operands[1].mem.scale==4 and k.operands[1].mem.disp>0x1000:
                o=k.operands[1].mem.disp; r=[]
                while len(r)<4096:
                    v=struct.unpack_from('<I',img,o+4*len(r))[0]
                    if not s.rva<=v<e: break
                    r.append(v)
                return r
    # operands
    def ea(s,k,o):
        m=o.mem; t=[]
        if m.segment: raise Unsup('seg')
        if m.base==X86_REG_RIP: return f'(g_img+{k.address+k.size+m.disp:#x}ull)'
        if m.base: t.append(f'r{GP[k.reg_name(m.base)][0]}')
        if m.index: t.append(f'r{GP[k.reg_name(m.index)][0]}*{m.scale}')
        t.append(f'{m.disp&0xffffffffffffffff:#x}ull'); return '('+'+'.join(t)+')'
    def get(s,k,o,sz=None):
        sz=sz or o.size
        if o.type==X86_OP_IMM: return f'((u{sz*8}){o.imm&0xffffffffffffffff:#x}ull)'
        if o.type==X86_OP_REG:
            n=k.reg_name(o.reg)
            if n not in GP: raise Unsup('reg '+n)
            i,z,h=GP[n]; return f'((u{z*8})(r{i}>>8))' if h else f'((u{z*8})r{i})'
        return f'M{sz*8}({s.ea(k,o)})'
    def put(s,k,o,v):
        if o.type==X86_OP_REG:
            i,z,h=GP[k.reg_name(o.reg)]
            if h: return f'r{i}=(r{i}&~0xff00ull)|((u64)(u8)({v})<<8);'
            if z>=4: return f'r{i}=(u{z*8})({v});'
            mk=(1<<z*8)-1; return f'r{i}=(r{i}&~{mk:#x}ull)|(u{z*8})({v});'
        return f'M{o.size*8}({s.ea(k,o)})=({v});'
    def x(s,k,o): 
        n=k.reg_name(o.reg)
        if not n.startswith('xmm'): raise Unsup(n)
        return 'x'+n[3:]
    def isx(s,k,o): return o.type==X86_OP_REG and k.reg_name(o.reg).startswith('xmm')
    def vs(s,k,o,f):  # scalar lane source, f in s0,d0,i0,q0
        return f'{s.x(k,o)}.{f}[0]' if s.isx(k,o) else {'f':'MF','d':'MD','i':'M32','q':'M64'}[f]+f'({s.ea(k,o)})'
    def vv(s,k,o): return s.x(k,o) if s.isx(k,o) else f'MV({s.ea(k,o)})'
    def op(s,k):
        m=k.mnemonic; O=k.operands; g=lambda i,z=None:s.get(k,O[i],z); nx=k.address+k.size
        if m in('nop','endbr64','pause','prefetchw','wait') : return ''
        if m in('int3','ud2'): return f'SAVE;lift_trap(c,{k.address:#x});return;'
        if m in('mov','movabs'): return s.put(k,O[0],g(1,O[0].size if O[1].type==X86_OP_IMM else None))
        if m=='lea': return s.put(k,O[0],s.ea(k,O[1]))
        if m=='movzx': return s.put(k,O[0],g(1))
        if m in('movsx','movsxd'): return s.put(k,O[0],f'(s{O[0].size*8})(s{O[1].size*8}){g(1)}')
        if m in('add','sub','cmp','and','or','xor','test','adc','sbb'):
            z=O[0].size*8
            if m=='xor' and O[0].type==O[1].type==X86_OP_REG and O[0].reg==O[1].reg: return f'cf=of=sf=0;zf=pf=1;'+s.put(k,O[0],'0')
            M={'cmp':'SUB','test':'AND'}.get(m,m.upper()); t=f'{{u{z} a={g(0)},b=(u{z}){g(1,O[0].size)},t;F{M}({z});'
            return t+('' if m in('cmp','test') else s.put(k,O[0],'t'))+'}'
        if m in('inc','dec'):
            z=O[0].size*8; return f'{{u{z} a={g(0)},b=1,t;u8 cs=cf;F{"ADD" if m=="inc" else "SUB"}({z});cf=cs;{s.put(k,O[0],"t")}}}'
        if m=='neg': z=O[0].size*8; return f'{{u{z} a=0,b={g(0)},t;FSUB({z});{s.put(k,O[0],"t")}}}'
        if m=='not': return s.put(k,O[0],f'~{g(0)}')
        if m in('shl','shr','sar','sal','rol','ror'):
            z=O[0].size*8; n='1' if len(O)<2 else g(1,1); M=m.upper().replace('SAL','SHL')
            return f'{{u{z} a={g(0)},t=a;u32 n={n}&{63 if z==64 else 31};if(n){{F{M}({z});{s.put(k,O[0],"t")}}}}}' if not(O[0].type==X86_OP_REG and O[0].size==4) else f'{{u32 a={g(0)},t=a;u32 n={n}&31;if(n){{F{M}(32);}}{s.put(k,O[0],"t")}}}'
        if m=='imul' and len(O)>1:
            z=O[0].size*8; a,b=(g(0),g(1)) if len(O)==2 else (g(1),g(2,O[0].size))
            return f'{{s{z} t;cf=of=__builtin_mul_overflow((s{z}){a},(s{z}){b},&t);{s.put(k,O[0],"t")}}}'
        if m in('mul','imul','div','idiv'):
            z=O[0].size*8
            if z<32: raise Unsup(m+str(z))
            return f'{{u{z} b={g(0)};{m.upper()}{z}}}'
        if m=='cdqe': return 'r0=(s64)(s32)r0;'
        if m=='cwde': return 'r0=(u32)(s32)(s16)r0;'
        if m=='cdq': return 'r2=(u32)((s32)r0>>31);'
        if m=='cqo': return 'r2=(u64)((s64)r0>>63);'
        if m in('bt','bts','btr','btc'):
            z=O[0].size*8
            if O[0].type==X86_OP_MEM and O[1].type==X86_OP_REG: raise Unsup('bt mem')
            t=f'{{u{z} a={g(0)},n=(u{z}){g(1,O[0].size)}&{z-1};cf=(a>>n)&1;'
            e={'bt':'','bts':'a|((u%d)1<<n)'%z,'btr':'a&~((u%d)1<<n)'%z,'btc':'a^((u%d)1<<n)'%z}[m]
            return t+(s.put(k,O[0],e) if e else '')+'}'
        if m=='push': return f'{{u64 t={g(0,8)};r4-=8;M64(r4)=t;}}'
        if m=='pop': return f'{{u64 t=M64(r4);r4+=8;{s.put(k,O[0],"t")}}}'
        if m=='xchg': 
            z=O[0].size*8
            if O[0].type==X86_OP_MEM or O[1].type==X86_OP_MEM:
                a,b=(0,1) if O[0].type==X86_OP_MEM else (1,0)
                return f'{{u{z} t=__atomic_exchange_n((u{z}*){s.ea(k,O[a])},{g(b)},5);{s.put(k,O[b],"t")}}}'
            return f'{{u{z} a={g(0)},b={g(1)};{s.put(k,O[0],"b")}{s.put(k,O[1],"a")}}}'
        if m=='lock cmpxchg':
            z=O[0].size*8; return f'{{u{z} a=(u{z})r0,b=a,t;__atomic_compare_exchange_n((u{z}*){s.ea(k,O[0])},&b,{g(1)},0,5,5);{{u{z} o=b;b=o;FSUB({z});if(!zf){"r0=o" if z>=32 else "r0=(r0&~%#xull)|o"%((1<<z)-1)};}}}}'
        if m in('lock xadd',): z=O[0].size*8; return f'{{u{z} b={g(1)},a=__atomic_fetch_add((u{z}*){s.ea(k,O[0])},b,5),t;FADD({z});{s.put(k,O[1],"a")}}}'
        if m in('lock inc','lock dec','lock add','lock or','lock and'):
            z=O[0].size*8; q=m[5:]; b='1' if len(O)<2 else g(1,O[0].size); f={'inc':'add','dec':'sub'}.get(q,q)
            return f'{{u{z} b={b},a=__atomic_fetch_{f}((u{z}*){s.ea(k,O[0])},b,5),t;u8 cs=cf;F{f.upper()}({z});{"cf=cs;" if q in("inc","dec") else ""}}}'
        if m in('rep movsb','rep movsq','rep movsd'): z={'b':1,'d':4,'q':8}[m[-1]]; return f'while(r1){{M{z*8}(r7)=M{z*8}(r6);r6+={z};r7+={z};r1--;}}'
        if m in('rep stosb','rep stosd','rep stosq','rep stosw'): z={'b':1,'w':2,'d':4,'q':8}[m[-1]]; return f'while(r1){{M{z*8}(r7)=(u{z*8})r0;r7+={z};r1--;}}'
        # control
        if m=='ret': return 'r4+=8;SAVE;return;'
        if m=='call':
            h=f'r4-=8;M64(r4)=g_img+{nx:#x}ull;'
            if O[0].type==X86_OP_IMM: s.calls.add(O[0].imm); return h+f'SAVE;F_{O[0].imm:x}(c);LOAD;'+(f'SAVE;lift_trap(c,{k.address:#x});return;' if k.address in s.noret else '')
            s.ind=True; return f'{{u64 t={g(0)};{h}SAVE;lift_icall(c,t);LOAD;}}'
        if m=='jmp':
            if O[0].type==X86_OP_IMM:
                if O[0].imm in s.ins: return f'goto L{O[0].imm:x};'
                s.calls.add(O[0].imm); return f'SAVE;F_{O[0].imm:x}(c);return;'
            if k.address in s.tables:
                return f'switch({g(0)}-g_img){{'+''.join(f'case {t:#x}:goto L{t:x};' for t in sorted(set(s.tables[k.address])))+f'default:SAVE;lift_trap(c,{k.address:#x});return;}}'
            s.ind=True; return f'{{u64 t={g(0)};SAVE;lift_icall(c,t);return;}}'
        if m[0]=='j' and m[1:] in CC:
            t=O[0].imm
            if t in s.ins: return f'if({CC[m[1:]]})goto L{t:x};'
            s.calls.add(t); return f'if({CC[m[1:]]}){{SAVE;F_{t:x}(c);return;}}'
        if m.startswith('cmov'): return s.put(k,O[0],f'{CC[m[4:]]}?{g(1)}:{g(0)}')
        if m.startswith('set'): return s.put(k,O[0],CC[m[3:]])
        # SSE
        if m in('movups','movaps','movdqa','movdqu','movupd','movapd'):
            return f'{s.x(k,O[0])}={s.vv(k,O[1])};' if s.isx(k,O[0]) else f'MV({s.ea(k,O[0])})={s.x(k,O[1])};'
        if m in('movss','movsd'):
            f,n=('i',4) if m=='movss' else ('q',2)
            if not s.isx(k,O[0]): return f'{"M32" if f=="i" else "M64"}({s.ea(k,O[0])})={s.x(k,O[1])}.{f}[0];'
            d=s.x(k,O[0])
            if s.isx(k,O[1]): return f'{d}.{f}[0]={s.x(k,O[1])}.{f}[0];'
            return f'{d}=(V){{0}};{d}.{f}[0]={s.vs(k,O[1],f)};'
        if m in('movd','movq'):
            f='q' if m=='movq' or O[0].size==8 or O[1].size==8 and not s.isx(k,O[1]) else 'i'
            if s.isx(k,O[0]):
                v=s.vs(k,O[1],f) if s.isx(k,O[1]) else g(1); return f'{{u64 t={v};{s.x(k,O[0])}=(V){{0}};{s.x(k,O[0])}.{f}[0]=t;}}'
            return s.put(k,O[0],f'{s.x(k,O[1])}.{f}[0]')
        if m in('movhps','movhpd','movlps','movlpd'):
            l=int(m[3]=='h'); return f'{s.x(k,O[0])}.q[{l}]=M64({s.ea(k,O[1])});' if s.isx(k,O[0]) else f'M64({s.ea(k,O[0])})={s.x(k,O[1])}.q[{l}];'
        if m=='movhlps': return f'{s.x(k,O[0])}.q[0]={s.x(k,O[1])}.q[1];'
        if m=='movlhps': return f'{s.x(k,O[0])}.q[1]={s.x(k,O[1])}.q[0];'
        A={'add':'+','sub':'-','mul':'*','div':'/'}
        r=re.fullmatch('(add|sub|mul|div)(ss|sd|ps|pd)',m)
        if r:
            f='f' if m[-1]=='s' else 'd'; d=s.x(k,O[0])
            if m[-2]=='s': return f'{d}.{f}[0]{A[r[1]]}={s.vs(k,O[1],f)};'
            return f'{{V b={s.vv(k,O[1])};{d}.v{f}{A[r[1]]}=b.v{f};}}'
        r=re.fullmatch('(min|max)(ss|sd|ps|pd)',m)
        if r:
            f='f' if m[-1]=='s' else 'd'; d=s.x(k,O[0]); c='<' if r[1]=='min' else '>'; n=1 if m[-2]=='s' else (4 if f=='f' else 2)
            b=f'b.{f}[0]={s.vs(k,O[1],f)}' if n==1 else f'b={s.vv(k,O[1])}'
            return f'{{V b;{b};for(int i=0;i<{n};i++)if(!({d}.{f}[i]{c}b.{f}[i])){d}.{f}[i]=b.{f}[i];}}'
        if m in('sqrtss','sqrtsd'): f='f' if m[-1]=='s' else 'd'; return f'{s.x(k,O[0])}.{f}[0]=__builtin_sqrt{"f" if f=="f" else ""}({s.vs(k,O[1],f)});'
        if m in('sqrtps','sqrtpd'): f,n=('f',4) if m[-1]=='s' else ('d',2); return f'{{V b={s.vv(k,O[1])};for(int i=0;i<{n};i++){s.x(k,O[0])}.{f}[i]=__builtin_sqrt{"f" if f=="f" else ""}(b.{f}[i]);}}'
        L={'xorps':'^','xorpd':'^','pxor':'^','andps':'&','andpd':'&','pand':'&','orps':'|','orpd':'|','por':'|'}
        if m in L: return f'{{V b={s.vv(k,O[1])};{s.x(k,O[0])}.vq{L[m]}=b.vq;}}'
        if m in('andnps','andnpd','pandn'): return f'{{V b={s.vv(k,O[1])};{s.x(k,O[0])}.vq=~{s.x(k,O[0])}.vq&b.vq;}}'
        if m in('comiss','ucomiss','comisd','ucomisd'):
            f='f' if m.endswith('ss') else 'd'; return f'{{{"float" if f=="f" else "double"} a={s.x(k,O[0])}.{f}[0],b={s.vs(k,O[1],f)};u8 u=a!=a||b!=b;zf=u||a==b;pf=u;cf=u||a<b;of=sf=0;}}'
        if m=='cvtss2sd': return f'{s.x(k,O[0])}.d[0]={s.vs(k,O[1],"f")};'
        if m=='cvtsd2ss': return f'{s.x(k,O[0])}.f[0]=(float){s.vs(k,O[1],"d")};'
        if m in('cvtsi2ss','cvtsi2sd'): f,t=('f','float') if m[-1]=='s' else('d','double'); return f'{s.x(k,O[0])}.{f}[0]=({t})(s{O[1].size*8}){g(1)};'
        if m in('cvttss2si','cvttsd2si'): z=O[0].size*8; return s.put(k,O[0],f'cvtt{z}({s.vs(k,O[1],"f" if m[4:6]=="ss" else "d")})')
        if m=='cvtdq2ps': return f'{{V b={s.vv(k,O[1])};for(int i=0;i<4;i++){s.x(k,O[0])}.f[i]=(float)(s32)b.i[i];}}'
        if m=='cvtdq2pd': return f'{{V b;b.q[0]={s.vs(k,O[1],"q")};for(int i=0;i<2;i++){s.x(k,O[0])}.d[i]=(s32)b.i[i];}}'
        if m=='cvtps2pd': return f'{{V b;b.q[0]={s.vs(k,O[1],"q")};for(int i=0;i<2;i++){s.x(k,O[0])}.d[i]=b.f[i];}}'
        if m=='cvtpd2ps': return f'{{V b={s.vv(k,O[1])},t={{0}};for(int i=0;i<2;i++)t.f[i]=(float)b.d[i];{s.x(k,O[0])}=t;}}'
        if m in('shufps','pshufd'):
            i=O[2].imm; a=s.x(k,O[0]) if m=='shufps' else 'b'; return f'{{V b={s.vv(k,O[1])},a={a},t;t.i[0]=a.i[{i&3}];t.i[1]=a.i[{i>>2&3}];t.i[2]=b.i[{i>>4&3}];t.i[3]=b.i[{i>>6&3}];{s.x(k,O[0])}=t;}}'
        if m in('unpcklps','punpckldq'): d=s.x(k,O[0]); return f'{{V b={s.vv(k,O[1])},a={d};{d}.i[1]=b.i[0];{d}.i[2]=a.i[1];{d}.i[3]=b.i[1];}}'
        if m in('unpckhps','punpckhdq'): d=s.x(k,O[0]); return f'{{V b={s.vv(k,O[1])},a={d};{d}.i[0]=a.i[2];{d}.i[1]=b.i[2];{d}.i[2]=a.i[3];{d}.i[3]=b.i[3];}}'
        if m in('unpcklpd','punpcklqdq'): return f'{{V b={s.vv(k,O[1])};{s.x(k,O[0])}.q[1]=b.q[0];}}'
        if m in('unpckhpd','punpckhqdq'): d=s.x(k,O[0]); return f'{{V b={s.vv(k,O[1])};{d}.q[0]={d}.q[1];{d}.q[1]=b.q[1];}}'
        if m in('psrldq','pslldq'):
            d=s.x(k,O[0]); n=min(O[1].imm,16)*8
            if n>=128: return f'{d}=(V){{0}};'
            return f'{d}.o{">>" if m=="psrldq" else "<<"}={n};'
        if m in('paddd','psubd','paddq','psubq','paddw','paddb'): l={'d':'vi','q':'vq','w':'vw','b':'vb'}[m[-1]]; return f'{{V b={s.vv(k,O[1])};{s.x(k,O[0])}.{l}{"+" if m[1]=="a" else "-"}=b.{l};}}'
        raise Unsup(m)
    def emit(s):
        b=[f'void F_{s.rva:x}(C*c){{DECL;LOAD;']; pend=None
        for a in sorted(s.ins):
            if pend is not None and pend!=a: b.append(f' goto L{pend:x};')
            k=s.ins[a]; b.append((f'L{a:x}:;' if a in s.leaders or pend!=a else ' ')+s.op(k)); s.leaders.add(a) if pend!=a else 0
            pend=None if k.mnemonic in('ret','jmp','int3','ud2') or a in s.noret else a+k.size
        b.append('}'); return '\n'.join(b)
