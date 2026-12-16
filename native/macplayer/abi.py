"""What the game's own IL2CPP says about every internal call: exact name (nested classes included), and each argument and
the result with its real size and shape. Used by signatures.py to write the bridge, and by itself to list what a
plain integer call would get wrong:  (cd build/macplayer && env ... python3 ../../native/macplayer/abi.py)"""
import ctypes as c
assembly=None
def call(name,*args,t=c.c_void_p):
    f=getattr(assembly,'il2cpp_'+name); f.restype=t
    return f(*[c.c_void_p(x) if isinstance(x,int) else x for x in args])
def text(name,x): return (call(name,x,t=c.c_char_p) or b'').decode()
PRIM={1:'void',2:'uint8_t',3:'uint16_t',4:'int8_t',5:'uint8_t',6:'int16_t',7:'uint16_t',8:'int32_t',9:'uint32_t',10:'int64_t',11:'uint64_t',12:'float',13:'double',24:'int64_t',25:'uint64_t'}
structs={}
def flat(cl,base=0):
    """(offset, C type) of every primitive field, in order"""
    out=[]; it=c.c_void_p()
    while (f:=call('class_get_fields',cl,c.byref(it))):
        if call('field_get_flags',f,t=c.c_int)&0x10: continue   # static
        p=call('field_get_type',f); k=shape(p); off=base+call('field_get_offset',f,t=c.c_size_t)-16
        out+= [(off+o,t) for o,t in structs[k][1]] if k in structs else [(off,k)]
    return out
def full(cl):
    outer=call('class_get_declaring_type',cl); n=text('class_get_name',cl)
    if outer: return full(outer)+'/'+n
    ns=text('class_get_namespace',cl); return ns+'.'+n if ns else n
def shape(p):
    """C type an argument or a result has at the machine level; 'S_...' for a struct by value"""
    if call('type_is_byref',p,t=c.c_bool): return 'U'
    tag=call('type_get_type',p,t=c.c_int)
    if tag in PRIM: return PRIM[tag]
    if tag not in (17,21): return 'U'          # class, string, array, pointer, function pointer
    cl=call('class_from_type',p)
    if not call('class_is_valuetype',cl,t=c.c_bool): return 'U'
    if call('class_is_enum',cl,t=c.c_bool): return shape(call('class_enum_basetype',cl))
    al=c.c_uint(); size=call('class_value_size',cl,c.byref(al),t=c.c_int)
    k='S_'+''.join(x if x.isalnum() else '_' for x in full(cl))+f'_{size}'
    if k not in structs:
        structs[k]=(size,[],al.value); structs[k]=(size,flat(cl),al.value)
    return k
def icalls():
    n=c.c_ulong(); arr=call('domain_get_assemblies',call('domain_get'),c.byref(n),t=c.POINTER(c.c_void_p)); seen=set()
    def walk(cl):
        if cl in seen: return
        seen.add(cl); it=c.c_void_p()
        while (m:=call('class_get_methods',cl,c.byref(it))):
            fl=c.c_uint(); attr=call('method_get_flags',m,c.byref(fl),t=c.c_uint)
            if fl.value&4096:
                args=[] if attr&16 else ['U']
                args+=[shape(call('method_get_param',m,j)) for j in range(call('method_get_param_count',m,t=c.c_uint))]
                yield full(cl)+'::'+text('method_get_name',m),shape(call('method_get_return_type',m)),tuple(args)
        it=c.c_void_p()
        while (x:=call('class_get_nested_types',cl,c.byref(it))): yield from walk(x)
    for i in range(n.value):
        im=call('assembly_get_image',arr[i])
        for k in range(call('image_get_class_count',im)): yield from walk(call('image_get_class',im,k))
def start(path='./UnityPlayer.app/Contents/Frameworks/GameAssembly.dylib'):
    global assembly; assembly=c.CDLL(path); call('set_data_dir',b'il2cpp_data')
    if not call('init',b'Main',t=c.c_bool): raise RuntimeError('il2cpp_init')
if __name__=='__main__':
    import os,collections
    old=set(l.split('"')[1] for l in open('signatures.inc') if l.startswith('{"'))
    start(); I=list(icalls()); reg=set(open('/tmp/claude-icalls.txt').read().split('\n')) if os.path.exists('/tmp/claude-icalls.txt') else None
    print(len(I),'internal calls')
    def cat(nm,r,a):
        o=[]
        if any(x.startswith('S_') for x in a): o.append('struct argument')
        if r.startswith('S_'): o.append('struct result')
        if ({'float','double'}&set((r,)+a)) and nm not in old: o.append('float, not bridged')
        if len(a)>8 and nm not in old: o.append('more than 8 arguments, not bridged')
        if ({'int8_t','uint8_t','int16_t','uint16_t'}&set(a)): o.append('narrow argument')
        return o
    G=collections.defaultdict(list)
    for nm,r,a in I:
        for k in cat(nm,r,a): G[k].append((nm,r,a))
    for k,v in G.items():
        print('##',k,len(v))
        if k!='narrow argument':
            for nm,r,a in v: print('  ',r,nm+'('+', '.join(a)+')')
    for k,v in structs.items(): print(k,v)
