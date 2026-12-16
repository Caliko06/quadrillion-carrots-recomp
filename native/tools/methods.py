"""Every method of the game with its address in GameAssembly.dll (methods.txt) and every field with offset, type and constant value
(fields.txt), asked to the game's own IL2CPP without starting the game.  bash native/macplayer/abi.sh ../tools/methods.py"""
import sys,os,ctypes as c
sys.path.insert(0,os.path.dirname(__file__)+'/../macplayer'); import abi
from abi import call,text,full
open('signatures.inc').close(); BASE=0x10011000000; cwd=os.getcwd()   # where w64 maps GameAssembly.dll
cwd=os.getcwd(); abi.start()
def tn(p): return text('type_get_name',p)
n=c.c_ulong(); arr=call('domain_get_assemblies',call('domain_get'),c.byref(n),t=c.POINTER(c.c_void_p))
M=open(cwd+'/methods.txt','w'); F=open(cwd+'/fields.txt','w'); seen=set()
def walk(cl):
    if cl in seen: return
    seen.add(cl); nm=full(cl); par=call('class_get_parent',cl)
    F.write(f'== {nm} : {full(par) if par else ""}\n'); it=c.c_void_p()
    while (f:=call('class_get_fields',cl,c.byref(it))):
        fl=call('field_get_flags',f,t=c.c_int); t=call('field_get_type',f); tag=call('type_get_type',t,t=c.c_int); v=''
        if fl&0x40 and tag!=14 and tag not in(0x12,0x1c):
            b=(c.c_byte*16)(); call('field_static_get_value',f,b); r=bytes(b)
            if tag==12: v=' = %g'%c.c_float.from_buffer_copy(r).value
            elif tag==13: v=' = %g'%c.c_double.from_buffer_copy(r).value
            else: v=' = %d'%int.from_bytes(r[:{2:1,3:2,4:1,5:1,6:2,7:2,10:8,11:8}.get(tag,4)],'little')
        F.write(f"  {'static ' if fl&0x10 else ''}{call('field_get_offset',f,t=c.c_size_t):#x} {tn(t)} {text('field_get_name',f)}{v}\n")
    it=c.c_void_p()
    while (m:=call('class_get_methods',cl,c.byref(it))):
        a=c.cast(m,c.POINTER(c.c_uint64))[0]; fl=c.c_uint(); st=call('method_get_flags',m,c.byref(fl),t=c.c_uint)&16
        p=', '.join(tn(call('method_get_param',m,j)) for j in range(call('method_get_param_count',m,t=c.c_uint)))
        M.write(f"{a-BASE if a else 0:x} {'static ' if st else ''}{tn(call('method_get_return_type',m))} {nm}::{text('method_get_name',m)}({p})\n")
    it=c.c_void_p()
    while (x:=call('class_get_nested_types',cl,c.byref(it))): walk(x)
for i in range(n.value):
    im=call('assembly_get_image',arr[i])
    for k in range(call('image_get_class_count',im)): walk(call('image_get_class',im,k))
M.close(); F.close(); os._exit(0)
