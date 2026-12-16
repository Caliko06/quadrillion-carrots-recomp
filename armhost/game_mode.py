#!/usr/bin/env python3
"""Mark the isolated Wine loader as a game, so macOS turns on Game Mode while it is fullscreen.

The process that owns the game window is lib/wine/aarch64-unix/wine, and macOS reads the
Info.plist embedded in that binary (__TEXT,__info_plist), not the .app that launched it. The
section cannot grow, so the XML is re-serialised without indentation and padded to its old size.

  game_mode.py <build/fex>   patch and ad-hoc sign (idempotent)
"""
import os, plistlib, shutil, subprocess, sys

loader = f"{sys.argv[1]}/runtime/install/lib/wine/aarch64-unix/wine"
data = open(loader, "rb").read()
start = data.index(b"<?xml")
end = data.index(b"</plist>", start) + len(b"</plist>")
info = plistlib.loads(data[start:end])
if info.get("LSSupportsGameMode"):
    sys.exit(0)
info.update(LSApplicationCategoryType="public.app-category.games", LSSupportsGameMode=True)
xml = b"".join(line.strip() for line in plistlib.dumps(info).splitlines())
xml = xml.replace(b'"?><!DOCTYPE', b'"?>\n<!DOCTYPE', 1)
assert len(xml) <= end - start, f"plist grew: {len(xml)} > {end - start}"
xml = xml.replace(b"</plist>", b" " * (end - start - len(xml)) + b"</plist>")
tmp = loader + ".new"
open(tmp, "wb").write(data[:start] + xml + data[end:])
shutil.copymode(loader, tmp)
subprocess.run(["codesign", "--force", "--sign", "-", "--identifier", "org.winehq.wine", tmp], check=True)
os.replace(tmp, loader)  # new inode: processes already running keep the old one
