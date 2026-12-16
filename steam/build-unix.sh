#!/bin/bash
# unix half of lsteamclient (arm64), linked against the runtime's ntdll.so
B="$(cd "$(dirname "$0")/../build" && pwd)"; S="$B/steam/dl/notproton/build/lsteamclient"; W="$B/steam/dl/wine/include"; I="$B/fex/runtime/install/include/wine"
cd "$S"
export S W I B
grep -oE '[A-Za-z0-9_]+\.cpp' Makefile.in | xargs -P 10 -I{} sh -c 'o="$B/steam/obj/${1%.cpp}.o"; [ -f "$o" ] || clang++ -arch arm64 -std=c++17 -I. -I"$B/steam/inc" -I"$I/windows" -I"$W" -I"$I" -D__WINESRC__ -DSTEAM_API_EXPORTS -Dprivate=public -Dprotected=public -DWINE_UNIX_LIB -fPIC -O1 -w -c -o "$o" "$1"' _ {}
clang++ -arch arm64 -o "$B/steam/lsteamclient.so" -dynamiclib -install_name @rpath/lsteamclient.so -Wl,-rpath,@loader_path/ $(grep -oE '[A-Za-z0-9_]+\.cpp' Makefile.in | sed "s|\(.*\)\.cpp|$B/steam/obj/\1.o|") "$B/fex/runtime/install/lib/wine/aarch64-unix/ntdll.so" -Wl,-undefined,dynamic_lookup
echo LINK=$?
