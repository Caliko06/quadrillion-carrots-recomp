#!/bin/bash
# rebuild only the injected library (bootstrap.m and its headers)
cd "$(dirname "$0")/../.." && clang -O2 -dynamiclib -fno-objc-arc -Wno-deprecated-declarations native/macplayer/bootstrap.m -framework Cocoa -framework AudioUnit -framework Metal -framework QuartzCore -framework IOKit -lIOReport -o build/macplayer/UnityPlayer.app/Contents/Frameworks/Startup.dylib
