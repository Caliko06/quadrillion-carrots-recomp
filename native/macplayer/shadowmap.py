"""Set the size of the main light's shadow map: the game's "High" shadow quality and the URP asset default.

  shadowmap.py <Data folder> <256|512|1024|2048|4096|8192>

The game ships 4096. On Apple GPUs the leaves of its trees cast shadows through an alpha-tested fragment shader
(discard), which keeps the tile renderer from rejecting hidden fragments: in The Clearing on an M5 the 4096 shadow
pass cost 18.99 ms of a 30.1 ms frame, 7.04 ms at 2048 (frame 15.6 ms), and the picture changed by 1.0/255 on average.

What applies in game is ShadowQualitySetting::ApplyQualityLevel: it copies the chosen ShadowQualityLevel
(resources.assets; Off, Low, Medium, High) into the URP asset, so the asset's own value only holds until settings load.
ShadowQualityLevel fields after the name: ShadowDistance, CascadeCount, SoftShadowsEnabled, SoftShadowQuality,
MainLightsShadows, MainLightShadowResolution, AdditionalLightsShadows, AdditionalLightShadowResolution.
Only the resolution changes: distance, 4 cascades and soft shadow quality stay as shipped.
URP asset (PC_RPAsset, globalgamemanagers.assets): m_RenderScale at +0x80, m_MainLightShadowsSupported +0xC0, resolution +0xC4."""
import struct, sys
from pathlib import Path

SIZES = (256, 512, 1024, 2048, 4096, 8192)

def patch(path, find, size):
    data = bytearray(path.read_bytes()); at = find(data)
    old = struct.unpack_from('<i', data, at)[0]; assert old in SIZES, (path.name, old)
    if old != size:
        struct.pack_into('<i', data, at, size)
        tmp = path.with_suffix('.new'); tmp.write_bytes(data); tmp.replace(path)   # a new file: the old one may be mapped
    print(path.name, 'shadow map', old, '->', size)

def high_level(data):
    # High is the only level with 4 cascades and main light shadows on (2); its name sits just before the fields.
    hits = []
    for at in range(0, len(data) - 36, 4):
        dist, cas, soft, sq = struct.unpack_from('<fiii', data, at)
        if not (cas == 4 and soft in (0, 1) and sq in (0, 1, 2, 3) and 1 <= dist <= 5000): continue
        for extra in (0, 4):   # game build 27552034 has one more field (1) after SoftShadowQuality
            mls, res, als, ares = struct.unpack_from('<iiii', data, at + 16 + extra)
            if mls == 2 and res in SIZES and als in (0, 1, 2) and ares in SIZES and data.rfind(b'\x04\0\0\0High', at - 0x60, at) >= 0:
                hits.append(at + 20 + extra)
    assert len(hits) == 1, f'High shadow level: {len(hits)} matches'
    return hits[0]

def urp_asset(data):
    name = struct.pack('<I', 10) + b'PC_RPAsset'; n = data.find(name); assert n >= 0 and data.find(name, n + 1) < 0, 'PC_RPAsset'
    base = n + len(name) + 2 - 44
    assert struct.unpack_from('<f', data, base + 0x80)[0] == 1.0, 'render scale expected at +0x80'
    assert struct.unpack_from('<i', data, base + 0xC0)[0] == 1, 'main light shadows expected on at +0xC0'
    return base + 0xC4

def main(folder, size):
    size = int(size); assert size in SIZES
    patch(Path(folder) / 'resources.assets', high_level, size)
    patch(Path(folder) / 'globalgamemanagers.assets', urp_asset, size)

main(*sys.argv[1:])
