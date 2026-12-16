#!/bin/bash
# The test tools that are loaded into the game on the Air
cd "$(dirname "$0")/../.." || exit 1
fw=(); for f in AppKit Metal QuartzCore ImageIO MetalPerformanceShaders; do fw+=(-framework $f); done
for t in drive gpulab; do clang -O2 -dynamiclib -fno-objc-arc -Wno-everything native/tools/$t.m "${fw[@]}" -o build/macplayer/$t.dylib || exit 1; done
