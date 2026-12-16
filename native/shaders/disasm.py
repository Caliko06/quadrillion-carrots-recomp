"""disasm.py <dylib> <symbols from nm -C of the dSYM> <start hex> <end hex>: disassemble a range of the stripped
Unity player and name branch targets and adrp+add data addresses from the dSYM symbol list."""
import bisect, re, subprocess, sys
dylib, symfile, a, b = sys.argv[1:5]
syms = []
for line in open(symfile):
    p = line.rstrip('\n').split(' ', 2)
    if len(p) == 3: syms.append((int(p[0], 16), p[2]))
syms.sort(); keys = [s[0] for s in syms]
def name(v):
    i = bisect.bisect_right(keys, v) - 1
    if i < 0: return ''
    off = v - syms[i][0]
    return syms[i][1][:110] + (f'+{off:#x}' if off else '')
out = subprocess.run(['objdump', '-d', '--no-show-raw-insn', f'--start-address={a}', f'--stop-address={b}', dylib],
                     capture_output=True, text=True).stdout
page = {}
for line in out.splitlines():
    m = re.match(r'\s*([0-9a-f]+):\s+(\S+)\s*(.*)', line)
    if not m: continue
    addr, op, args = int(m[1], 16), m[2], m[3]
    note = ''
    if op in ('bl', 'b') or op.startswith('b.') or op in ('cbz', 'cbnz', 'tbz', 'tbnz'):
        t = re.search(r'0x([0-9a-f]+)', args)
        if t and op in ('bl', 'b'): note = name(int(t[1], 16))
    if op == 'adrp':
        r = args.split(',')[0]; t = re.search(r'0x([0-9a-f]+)', args); page[r] = int(t[1], 16) if t else None
    elif op in ('add', 'ldr') and page:
        r = re.findall(r'(x\d+)', args)
        imm = re.search(r'#(0x[0-9a-f]+|\d+)', args)
        if len(r) >= 2 and r[1] in page and page[r[1]] is not None and imm:
            note = name(page[r[1]] + int(imm[1], 0))
    print(f'{addr:x}: {op} {args}' + (f'   ; {note}' if note else ''))
