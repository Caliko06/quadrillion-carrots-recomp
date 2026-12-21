"""Where this port's hand-found functions sit in the current game files: found by their instructions (rip displacements and
call/jump targets left out), so a game update needs no address by hand. Exactly one match or it stops.
  python3 native/tools/guestaddr.py      -> build/macplayer/guest.h (read by native/macplayer/vquery.h)"""
import os, re, pefile
R = os.path.dirname(os.path.abspath(__file__)) + '/../..'
BASE = 0x10011000000   # where w64 maps GameAssembly.dll (methods.py)
def pattern(text): return b''.join(b'.' if x == '??' else re.escape(bytes.fromhex(x)) for x in text.replace('REL', '?? ?? ?? ??').split())
# GC_get_stack_min (IL2CPP's collector, win32_threads.c); its two VirtualQuery calls return to +0x25 and +0x4e
STACK_MIN = pattern('40 53 48 83 ec 20 48 3b 0d REL 48 8b d9 74 1e 41 b8 30 00 00 00 48 8d 15 REL ff 15 REL 48 89 1d REL 0f 1f 40 00 '
                    '48 8b 1d REL 48 8d 15 REL 41 b8 30 00 00 00 48 8d 4b ff ff 15 REL')
# Burst's CPU level: 6/7 picks AVX2, anything else SSE2
BURST_LEVEL = pattern('55 48 83 ec 20 48 8d 6c 24 20 e8 REL 8b 05 REL 89 c2 f7 d2 b9 06 00 00 00 f7 c2 b4 c7 00 00')

def find(dll, code):
    hits = [m.start() for m in re.finditer(code, pefile.PE(dll, fast_load=True).get_memory_mapped_image(), re.S)]
    assert len(hits) == 1, f'{os.path.basename(dll)}: {len(hits)} matches'
    return hits[0]

if __name__ == '__main__':
    a = BASE + find(R + '/game/GameAssembly.dll', STACK_MIN)
    text = f'#define GC_STACK_MIN_1 {a + 0x25:#x}ull\n#define GC_STACK_MIN_2 {a + 0x4e:#x}ull\n'; out = R + '/build/macplayer/guest.h'
    os.makedirs(os.path.dirname(out), exist_ok=True)
    if not os.path.exists(out) or open(out).read() != text: open(out, 'w').write(text)
    print(text, end='')
