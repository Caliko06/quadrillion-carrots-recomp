"""Set the size of the main light's shadow map in the game's URP asset (PC_RPAsset, globalgamemanagers.assets).

  shadowmap.py <Data folder> <256|512|1024|2048|4096|8192>

The game ships 4096. On Apple GPUs the leaves of its trees cast shadows through an alpha-tested fragment shader
(discard), which keeps the tile renderer from rejecting hidden fragments: in The Clearing on an M5 the 4096 shadow
pass cost 18.99 ms of a 30.1 ms frame, 7.04 ms at 2048 (frame 15.6 ms), and the picture changed by 1.0/255 on average.
Field order of UniversalRenderPipelineAsset: m_RenderScale at +0x80, m_MainLightShadowsSupported +0xC0, resolution +0xC4."""
import struct, sys
from pathlib import Path

def main(folder, size):
    size = int(size); assert size in (256, 512, 1024, 2048, 4096, 8192)
    path = Path(folder) / 'globalgamemanagers.assets'; data = bytearray(path.read_bytes())
    name = struct.pack('<I', 10) + b'PC_RPAsset'; n = data.find(name); assert n >= 0 and data.find(name, n + 1) < 0, 'PC_RPAsset'
    base = n + len(name) + 2 - 44
    assert struct.unpack_from('<f', data, base + 0x80)[0] == 1.0, 'render scale expected at +0x80'
    assert struct.unpack_from('<i', data, base + 0xC0)[0] == 1, 'main light shadows expected on at +0xC0'
    old = struct.unpack_from('<i', data, base + 0xC4)[0]; assert old in (256, 512, 1024, 2048, 4096, 8192), old
    if old == size: print('shadow map', size); return
    struct.pack_into('<i', data, base + 0xC4, size)
    tmp = path.with_suffix('.new'); tmp.write_bytes(data); tmp.replace(path)   # a new file: the old one may be mapped
    print('shadow map', old, '->', size)

main(*sys.argv[1:])
