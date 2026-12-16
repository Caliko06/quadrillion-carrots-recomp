#!/bin/bash
cd "$(dirname "$0")/../.." && clang -O2 -dynamiclib -fno-objc-arc -Wno-everything native/tools/sim.m -framework AppKit -framework Metal -framework QuartzCore -framework ImageIO -framework MetalPerformanceShaders -o build/macplayer/sim.dylib
