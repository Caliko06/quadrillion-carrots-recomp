#!/bin/bash
# Fetch pinned sources and build the Steam bridge into build/steam (needs armhost/setup.sh first,
# Xcode clang and mingw-w64). Then: steam/run.sh --probe
set -e
H="$(cd "$(dirname "$0")" && pwd)"; B="$H/../build/steam"
mkdir -p "$B/dl" "$B/obj" "$B/pe" "$B/inc/wine"; : > "$B/inc/config.h"
fetch() { [ -d "$B/dl/$1" ] || { git init -q "$B/dl/$1"; git -C "$B/dl/$1" fetch -q --depth 1 "$2" "$3"; git -C "$B/dl/$1" checkout -q FETCH_HEAD; }; }
fetch notproton https://github.com/jhthorp/notproton 599ebf6a4cfa52b46c03299170ccbde8f8fe2205
fetch wine https://github.com/wine-mirror/wine 2cac6ccf33c0807f374dc96f5a20e35a2da86157
[ -d "$B/dl/notproton/build/lsteamclient" ] || "$B/dl/notproton/lsteamclient/fetch.sh"
cp "$B"/dl/wine/include/wine/{list,rbtree,asm}.h "$B/inc/wine/"
"$H/build-unix.sh"
"$H/build-pe.sh"
