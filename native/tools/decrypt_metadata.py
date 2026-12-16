#!/usr/bin/env python3
"""Decode the user's own GMEV-wrapped global-metadata.dat to standard Unity metadata.
Algorithm read from GameAssembly.dll 0x18034fd60: AES-256-CTR, key = rodata[0x341db48] ^ rep(rodata[0x341dd10]),
initial counter = file[8:24], body at 0x18. No key is stored here; it is read from the local DLL."""
import sys, struct, subprocess, pefile
game, out = sys.argv[1:3]
img = pefile.PE(f'{game}/GameAssembly.dll', fast_load=True).get_memory_mapped_image()
raw = open(f'{game}/Quadrillion_Carrots_Data/il2cpp_data/Metadata/global-metadata.dat','rb').read()
assert raw[:4] == b'GMEV'
mask = img[0x341dd10:0x341dd20]
key = bytes(b ^ mask[i & 15] for i, b in enumerate(img[0x341db48:0x341db68]))
pt = subprocess.run(['openssl','enc','-aes-256-ctr','-nopad','-K',key.hex(),'-iv',raw[8:24].hex()],input=raw[24:],capture_output=True,check=True).stdout
magic, ver = struct.unpack_from('<Ii', pt)
print(f'magic={magic:#x} version={ver} size={len(pt)}')
assert magic == 0xFAB11BAF
open(out,'wb').write(pt)
