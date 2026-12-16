#!/usr/bin/env python3
"""Extract the original highest-resolution RT_GROUP_ICON icon from the local Windows game executable.
Writes a standard multi-size .ico; no network and no game code is modified."""
import struct, sys
try:
    import pefile
except ImportError:
    sys.exit("extract_icon.py requires python3 pefile (pip install pefile)")

def main(src, out):
    pe = pefile.PE(src, fast_load=True)
    pe.parse_data_directories(directories=[pefile.DIRECTORY_ENTRY["IMAGE_DIRECTORY_ENTRY_RESOURCE"]])
    if not hasattr(pe, "DIRECTORY_ENTRY_RESOURCE"):
        sys.exit("no PE resource directory in %s" % src)
    groups, icons = [], {}
    for entry in pe.DIRECTORY_ENTRY_RESOURCE.entries:
        if entry.id == 14:  # RT_GROUP_ICON
            for name in entry.directory.entries:
                for lang in name.directory.entries:
                    groups.append(pe.get_data(lang.data.struct.OffsetToData, lang.data.struct.Size))
        elif entry.id == 3:  # RT_ICON
            for name in entry.directory.entries:
                for lang in name.directory.entries:
                    icons[name.id] = (lang.data.struct.Size, pe.get_data(lang.data.struct.OffsetToData, lang.data.struct.Size))
    if not groups or not icons:
        sys.exit("RT_GROUP_ICON/RT_ICON resources not found in %s" % src)
    group = max(groups, key=len)
    reserved, typ, count = struct.unpack_from("<HHH", group, 0)
    if reserved != 0 or typ != 1 or count == 0:
        sys.exit("invalid RT_GROUP_ICON header")
    entries = []
    for i in range(count):
        w, h, colors, res, planes, bpp, size, rid = struct.unpack_from("<BBBBHHIH", group, 6 + i * 14)
        if rid not in icons:
            continue
        w = w or 256
        h = h or 256
        entries.append((w, h, bpp, rid, icons[rid][1]))
    if not entries:
        sys.exit("icon group references missing RT_ICON resources")
    header = struct.pack("<HHH", 0, 1, len(entries))
    offset = 6 + 16 * len(entries)
    table, blobs = bytearray(), bytearray()
    for w, h, bpp, rid, data in entries:
        table += struct.pack("<BBBBHHII", w % 256, h % 256, 0, 0, 1, bpp, len(data), offset)
        offset += len(data)
        blobs += data
    with open(out, "wb") as f:
        f.write(header + table + blobs)
    print("extracted %d icon sizes from %s -> %s (largest %dx%d)" % (len(entries), src, out, max(e[0] for e in entries), max(e[1] for e in entries)))

if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: extract_icon.py GAME_EXE OUT_ICO")
    main(sys.argv[1], sys.argv[2])
