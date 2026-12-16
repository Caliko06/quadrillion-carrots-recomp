"""Ask the initialized local IL2CPP runtime for its own icall ABI."""
import ctypes as c
import json
from pathlib import Path

output=Path.cwd()/'signatures.inc'
assembly = c.CDLL('./UnityPlayer.app/Contents/Frameworks/GameAssembly.dylib')
def call(name,*args,t=c.c_void_p):
    f=getattr(assembly,'il2cpp_'+name)
    f.restype=t
    return f(*[c.c_void_p(x) if isinstance(x,int) else x for x in args])

def kind(p):
    if call('type_is_byref',p,t=c.c_bool):
        return 'U'
    tag=call('type_get_type',p,t=c.c_int)
    return {1:'void',2:'bool',4:'int8_t',5:'uint8_t',6:'int16_t',7:'uint16_t',
            8:'int',9:'unsigned',12:'float',13:'double',17:'int'}.get(tag,'U')

def methods():
    n=c.c_ulong()
    arr=call('domain_get_assemblies',call('domain_get'),c.byref(n),t=c.POINTER(c.c_void_p))
    for i in range(n.value):
        im=call('assembly_get_image',arr[i])
        if not call('image_get_name',im,t=c.c_char_p).startswith(b'UnityEngine'):
            continue
        for k in range(call('image_get_class_count',im)):
            cl=call('image_get_class',im,k)
            ns=call('class_get_namespace',cl,t=c.c_char_p).decode()
            cn=call('class_get_name',cl,t=c.c_char_p).decode()
            it=c.c_void_p()
            while (m:=call('class_get_methods',cl,c.byref(it))):
                flags=c.c_uint()
                attr=call('method_get_flags',m,c.byref(flags),t=c.c_uint)
                if not flags.value&4096:
                    continue
                mn=call('method_get_name',m,t=c.c_char_p).decode()
                args=[] if attr&16 else ['U']
                for j in range(call('method_get_param_count',m,t=c.c_uint)):
                    args.append(kind(call('method_get_param',m,j)))
                result=kind(call('method_get_return_type',m))
                if len(args)>8 or {'float','double'}.intersection(args+[result]):
                    yield ns+'.'+cn+'::'+mn,(result,tuple(args))

def generate():
    table={}
    for name,sig in methods():
        table.setdefault(sig,[]).append(name)
    for i,(result,args) in enumerate(table):
        params=','.join(args) or 'void'
        values=','.join(f'fp(c,{j}).{a[0]}' if a in ('float','double') else f'a64_slot(c,{j})' for j,a in enumerate(args))
        expr=f'(({result}(*)({params}))fn)({values})'
        if result in ('float','double'):
            expr=f'c->x[0].q[0]=((Bits){{.{result[0]}={expr}}}).u'
        elif result!='void':
            expr='c->r[0]='+expr
        yield f'static void cb{i}(cpu_t *c,U fn){{{expr};}}'
    yield 'static const Entry signatures[]={'
    for i,names in enumerate(table.values()):
        for name in names:
            yield f'{{{json.dumps(name)},cb{i}}},'
    yield '{NULL,NULL}};'

call('set_data_dir',b'il2cpp_data')
if not call('init',b'Main',t=c.c_bool):
    raise RuntimeError('il2cpp_init')
output.write_text('\n'.join(generate()))
