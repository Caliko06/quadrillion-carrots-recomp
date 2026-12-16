#!/usr/bin/env python3
"""Differential test: lifted ARM64 vs original x86-64 bytes under Unicorn, identical addresses, random inputs."""
import sys,random,ctypes,mmap,subprocess,struct,collections,os,time
sys.path.insert(0,os.path.dirname(__file__)); from lift import *
from unicorn import *; from unicorn.x86_const import *
game,out,N=sys.argv[1],sys.argv[2],int(sys.argv[3]); os.makedirs(out,exist_ok=True)
im=Image(game+'/GameAssembly.dll'); lo,hi=im.sections['il2cpp']; random.seed(7)
cand=[f[0] for f,ch in zip(im.fn,im.chained) if lo<=f[0]<hi and not ch]; random.shuffle(cand)
src={};why=collections.Counter();roots=[];ok=tot=0
for a in cand[:N]:
    tot+=1; need=[a];loc={}
    try:
        while need:
            r=need.pop()
            if r in src or r in loc: continue
            if len(loc)>6: raise Unsup('closure>6')
            f=Fn(im,r); t=f.emit()
            if f.ind: raise Unsup('indirect')
            loc[r]=t; need+=f.calls
        src.update(loc); roots.append(a)
    except Unsup as e: why[str(e)]+=1
print('sampled',tot,'self-contained lifted roots',len(roots),'funcs',len(src),why.most_common(12))
c=out+'/t.c'; open(c,'w').write('#include "lift_rt.h"\n'+''.join(f'void F_{a:x}(C*);' for a in src)+'\n'+'\n'.join(src.values())+
 '\n#include <setjmp.h>\n#include <signal.h>\nu64 g_img;static sigjmp_buf jb;void lift_trap(C*c,u32 a){siglongjmp(jb,2);}void lift_icall(C*c,u64 t){siglongjmp(jb,3);}\n'
 'static void h(int s){siglongjmp(jb,1);}\n__attribute__((visibility("default")))int run(void(*f)(C*),C*c){signal(SIGSEGV,h);signal(SIGBUS,h);int r=sigsetjmp(jb,1);if(r)return r;f(c);return 0;}\n')
t=time.time(); subprocess.run(['clang','-arch','arm64','-O2','-ffp-contract=off','-fno-strict-aliasing','-w','-shared','-I',os.path.dirname(__file__)+'/..',c,'-o',out+'/t.dylib'],check=True); print('clang s',round(time.time()-t,1))
L=ctypes.CDLL(out+'/t.dylib')
SZ=(len(im.img)+0xffff)&~0xffff; mem=mmap.mmap(-1,SZ); base=ctypes.addressof(ctypes.c_char.from_buffer(mem))
D=0x40000; dm=mmap.mmap(-1,D); db=ctypes.addressof(ctypes.c_char.from_buffer(dm))
img0=bytearray(im.img)+bytes(SZ-len(im.img))
# rebase
r=pefile.PE(game+'/GameAssembly.dll',fast_load=True).OPTIONAL_HEADER.DATA_DIRECTORY[5]; o=r.VirtualAddress;e=o+r.Size
while o<e:
    pg,n=struct.unpack_from('<II',img0,o)
    if not n: break
    for j in range(o+8,o+n,2):
        w=struct.unpack_from('<H',img0,j)[0]
        if w>>12==10:
            p=pg+(w&0xfff); struct.pack_into('<Q',img0,p,struct.unpack_from('<Q',img0,p)[0]-im.base+base)
    o+=n
img0=bytes(img0); mem[:]=img0; ctypes.c_uint64.in_dll(L,'g_img').value=base
uc=Uc(UC_ARCH_X86,UC_MODE_64); uc.mem_map(base,SZ); uc.mem_write(base,img0); uc.mem_map(db,D); STOP=0x1000; uc.mem_map(0,0x2000) if False else None
R=[UC_X86_REG_RAX,UC_X86_REG_RCX,UC_X86_REG_RDX,UC_X86_REG_RBX,UC_X86_REG_RSP,UC_X86_REG_RBP,UC_X86_REG_RSI,UC_X86_REG_RDI]+[UC_X86_REG_R8+i for i in range(8)]
CMP=[0,3,4,5,6,7,12,13,14,15]; NV=[3,4,5,6,7,12,13,14,15]
dlo,dhi=im.sections['.data']
class Ctx(ctypes.Structure): _fields_=[('b',ctypes.c_uint8*(16*8+16*16+16))]
res=collections.Counter(); bad=[]; tested=set(); RET=db+D-0x100
for a in roots:
    for trial in range(6):
        # heap full of self-pointers / small ints / floats so object chains resolve
        q=[]
        for i in range(0x3e000//8):
            z=random.random(); q.append(db+random.randrange(0,0x18000)//16*16 if z<.6 else random.randrange(0,5) if z<.85 else struct.unpack('<Q',struct.pack('<ff',random.uniform(-9,9),random.uniform(-9,9)))[0])
            if i>=0x1000: break
        pat=struct.pack(f'<{len(q)}Q',*q); blob=(pat*(D//len(pat)+1))[:D]
        regs=[random.getrandbits(64) for _ in range(16)]
        for i in (1,2,8,9): regs[i]=db+random.randrange(0,0x8000)//16*16 if random.random()<.75 else random.randrange(0,9)
        regs[4]=db+0x30008; blob=blob[:0x30008]+struct.pack('<Q',RET)+blob[0x30010:]
        xs=[struct.pack('<ffff',*[random.uniform(-50,50) for _ in range(4)]) for _ in range(16)]
        dm[:]=blob; uc.mem_write(db,blob); mem[dlo:dhi]=img0[dlo:dhi]; uc.mem_write(base+dlo,img0[dlo:dhi])
        for i in range(16): uc.reg_write(R[i],regs[i]); uc.reg_write(UC_X86_REG_XMM0+i,int.from_bytes(xs[i],'little'))
        uc.reg_write(UC_X86_REG_EFLAGS,2); ue=0
        try: uc.emu_start(base+a,RET,count=200000)
        except UcError: ue=1
        if not ue and uc.reg_read(UC_X86_REG_RIP)!=RET: res['uc-timeout']+=1; continue
        cb=ctypes.create_string_buffer(16*8+16*16+32); p=(ctypes.addressof(cb)+15)&~15
        ctypes.memmove(p,struct.pack('<16Q',*regs)+b''.join(xs),384)
        rc=L.run(ctypes.cast(getattr(L,f'F_{a:x}'),ctypes.c_void_p),ctypes.c_void_p(p))
        if ue: res['both-fault' if rc else 'DIFF-fault']+=1; (bad.append((hex(a),'native no fault')) if not rc else 0); continue
        if rc: res['DIFF-nativefault']+=1; bad.append((hex(a),'rc',rc)); continue
        o=ctypes.string_at(p,384); g=struct.unpack('<16Q',o[:128]); u=[uc.reg_read(x) for x in R]
        d=[i for i in range(16) if g[i]!=u[i]]
        dx=[i for i in range(16) if o[128+i*16:144+i*16]!=uc.reg_read(UC_X86_REG_XMM0+i).to_bytes(16,'little')]
        # return-address slots differ never: same numeric addresses are pushed
        dmem=bytes(dm)!=bytes(uc.mem_read(db,D)); dd=mem[dlo:dhi]!=bytes(uc.mem_read(base+dlo,dhi-dlo))
        if d or dx or dmem or dd: res['DIFF']+=1; bad.append((hex(a),'gpr',d,'xmm',dx,'mem',dmem,'data',dd))
        else: res['match']+=1; tested.add(a)
print(dict(res),'distinct functions with >=1 full completed match',len(tested)); print('bad',bad[:12])
