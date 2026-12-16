#!/bin/bash
# x86_64 PE half of lsteamclient, built with mingw-w64 (no Wine build tree needed)
export B="$(cd "$(dirname "$0")/../build" && pwd)"; export S="$B/steam/dl/notproton/build/lsteamclient"; export N="$B/fex/runtime/install/include"
cd "$S"
sed -i "" 's/\.Name, ".data", 5/.Name, ".vtmem", 6/' steamclient_main.c
export F="-I. -I$B/steam/inc -I$N/wine/windows -I$N/wine/msvcrt -I$N -D__WINESRC__ -D__WINE_PE_BUILD -D_UCRT -DSTEAM_API_EXPORTS -O1 -w -fno-strict-aliasing"
{ ls $(grep -oE '[A-Za-z0-9_]+\.c( |$)' Makefile.in); echo "$B/../steam/crt.c"; } | xargs -P 10 -I{} sh -c 'o="$B/steam/pe/$(basename "$1" .c).o"; [ "$o" -nt "$1" ] || x86_64-w64-mingw32-gcc $F -c -o "$o" "$1"' _ {}
awk 'BEGIN{print "LIBRARY lsteamclient.dll\nEXPORTS"} $2=="cdecl"{if($3=="-private")$3=$4; sub(/\(.*/,"",$3); print "  " $3}' lsteamclient.spec > "$B/steam/pe/lsteamclient.def"
printf 'LIBRARY ntdll.dll\nEXPORTS\n__wine_dbg_write\n__wine_dbg_get_channel_flags\n__wine_dbg_header\n__wine_dbg_output\n__wine_dbg_strdup\n' > "$B/steam/pe/winentdll.def"
x86_64-w64-mingw32-dlltool -d "$B/steam/pe/winentdll.def" -l "$B/steam/pe/libwinentdll.a"
x86_64-w64-mingw32-gcc -shared -static-libgcc -o "$B/steam/lsteamclient.dll" "$B"/steam/pe/*.o "$B/steam/pe/lsteamclient.def" "$B/steam/pe/libwinentdll.a" -lntdll -luser32 -lws2_32
echo LINK=$?
cp "$B/steam/lsteamclient.dll" "$B/steam/steamclient64.dll"
x86_64-w64-mingw32-gcc -O1 -static-libgcc -o "$B/steam/steamhost.exe" "$B/../steam/steamhost.c" -ladvapi32
mkdir -p "$B/steam/wine/aarch64-unix" && cp -f "$B/steam/lsteamclient.so" "$B/steam/wine/aarch64-unix/"
