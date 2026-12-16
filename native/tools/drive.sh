#!/bin/bash
cd "$(dirname "$0")/../.." && clang -O2 -dynamiclib -fno-objc-arc -Wno-everything native/tools/drive.m -framework AppKit -framework Metal -framework QuartzCore -framework ImageIO -o build/macplayer/drive.dylib
