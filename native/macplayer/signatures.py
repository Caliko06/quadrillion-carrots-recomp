"""Write signatures.inc: one typed call for every internal call that integer registers alone cannot carry.
A float travels in a different register file on each side, Windows leaves garbage above a bool or a byte that ARM64
code expects extended, and anything past eight arguments is on the stack. Names and types come from the game's IL2CPP (abi.py)."""
import json
from pathlib import Path
import abi
output=Path.cwd()/'signatures.inc'
FP=('float','double'); NARROW=('int8_t','uint8_t','int16_t','uint16_t')
def generate():
    table={}; n=0
    for name,result,args in abi.icalls():
        if name.startswith('System.'): continue       # implemented inside the game's own IL2CPP: never crosses
        if not (len(args)>8 or {*FP,*NARROW}&{result,*args} or any(x.startswith('S_') for x in (result,*args))): continue
        if any(x.startswith('S_') for x in (result,*args)): raise SystemExit(f'struct by value: {name} {result} {args}')
        table.setdefault((result,args),[]).append(name); n+=1
    for i,(result,args) in enumerate(table):
        values=','.join(f'fp(c,{j}).{a[0]}' if a in FP else f'({a})a64_slot(c,{j})' for j,a in enumerate(args))
        expr=f'(({result}(*)({",".join(args) or "void"}))fn)({values})'
        if result in FP: expr=f'c->x[0].q[1]=0; c->x[0].q[0]=((Bits){{.{result[0]}={expr}}}).u'
        elif result!='void': expr='c->r[0]=(U)'+expr
        yield f'static void cb{i}(cpu_t *c,U fn){{{expr};}}'
    yield 'static const Entry signatures[]={'
    for i,((result,args),names) in enumerate(table.items()):
        # only a bool, byte or short: 1 and, from bit 1 on, which arguments are bytes (bridge.c cleans those and calls as usual)
        narrow=int(len(args)<=8 and not {*FP}&{result,*args}) and 1|sum(2<<j for j,a in enumerate(args) if a=='uint8_t')
        for name in sorted(set(names)): yield f'{{{json.dumps(name)},cb{i},{narrow}}},'
    yield '{NULL,NULL,0}};'
    print(n,'typed calls,',len(table),'shapes',flush=True)
abi.start()
lines=list(generate())
output.write_text('\n'.join(lines))
