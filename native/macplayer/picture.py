"""Set how the 3D scene is scaled, through the game's own two knobs, so the interface stays at the display's resolution.

  picture.py <Data folder> <scale percent 50..100, step 5> <auto|linear|point|fsr|stp>

The High preset (resources.assets, GraphicsPreset list) holds the index of the game's "Render Scale" option,
which the player can still change in the menu. The upscaling filter is a field of the URP asset (globalgamemanagers.assets)."""
import struct, sys
from pathlib import Path

FILTERS = {'auto': 0, 'linear': 1, 'point': 2, 'fsr': 3, 'stp': 4}

def text(s): b = s.encode(); return struct.pack('<I', len(b)) + b + b'\0' * (-len(b) % 4)

def only(data, needle, what, start=0):
    at = data.find(needle, start)
    assert at >= 0, f'{what} not found'
    return at + len(needle)

def write(path, at, value):
    # A new file, never in place: the staged one may be a clone another run has mapped.
    data = bytearray(path.read_bytes()); old = struct.unpack_from('<i', data, at)[0]
    struct.pack_into('<i', data, at, value)
    tmp = path.with_suffix('.new'); tmp.write_bytes(data); tmp.replace(path)
    return old

def main(folder, percent, kind):
    folder, percent = Path(folder), int(percent)
    assert 50 <= percent <= 100 and percent % 5 == 0
    res = folder / 'resources.assets'; data = res.read_bytes()
    # The four-preset list is the only one whose High entry starts AAQuality, AntiAliasingType.
    high = only(data, text('High') + text('GUID:0b21f78433a545d4995764ac9bfa97cc'), 'High preset')
    while data.find(text('AntiAliasingType'), high, high + 80) < 0: high = only(data, text('High') + text('GUID:0b21f78433a545d4995764ac9bfa97cc'), 'High preset', high)
    at = only(data, text('RenderScale'), 'RenderScale', high)
    print('render scale', write(res, at, percent // 5 - 10) * 5 + 50, '->', percent)
    ggm = folder / 'globalgamemanagers.assets'; data = ggm.read_bytes()
    at = only(data, text('PC_RPAsset'), 'PC_RPAsset') - 44 + 0x84
    assert struct.unpack_from('<f', data, at - 4)[0] == 1.0, 'render scale field expected before the filter'
    print('filter', write(ggm, at, FILTERS[kind]), '->', FILTERS[kind])

main(*sys.argv[1:])
