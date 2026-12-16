#!/bin/bash
# relink GameAssembly.dylib after a change in bridge.c (the rest comes from build.py's objects)
cd "$(dirname "$0")/../../build/macplayer" || exit 1
objs=$(ls obj/*.o | grep -v '/[az].c.o$'; echo obj/a.c.o)   # mark/a.c and mark/z.c enclose the lifted code
fw=(); for f in Cocoa Metal QuartzCore IOSurface OpenGL AudioToolbox CoreAudio GameController Security; do fw+=(-framework $f); done
clang -arch arm64 -dynamiclib -O2 -g -Isrc -I. ../../native/macplayer/bridge.c ../../native/macplayer/unwind.cpp -lc++ $objs \
  $(ls ../daisy-src/build/app_Carrots/pre/src_m[1456]_*.o | LC_ALL=C sort) obj/z.c.o "${fw[@]}" -Wl,-w,-x,-exported_symbols_list,exports -o GameAssembly.new.dylib 2>&1 | grep -E 'error|Undefined|ld:' ; 
[ -f GameAssembly.new.dylib ] && mv GameAssembly.new.dylib UnityPlayer.app/Contents/Frameworks/GameAssembly.dylib && codesign -fs - UnityPlayer.app/Contents/Frameworks/GameAssembly.dylib
