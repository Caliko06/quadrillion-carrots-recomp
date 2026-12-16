#!/bin/bash
# build/steam-ro: a copy of the Steam bridge where, with CARROTS_STEAM_READONLY=1, every call that would
# change the account (stats, achievements, leaderboards, cloud files, workshop) is a logged no-op.
# Test runs use it so measurements never write to the real account. Needs steam/setup.sh first.
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
S="$ROOT/build/steam"; O="$ROOT/build/steam-ro"; L="$O/wine/aarch64-unix/lsteamclient.so"
[ "$L" -nt "$0" ] && [ "$L" -nt "$S/lsteamclient.so" ] && exit 0
rm -rf "$O"; cp -cR "$S" "$O"
export SRC="$O/dl/notproton/build/lsteamclient" O
export W="$S/dl/wine/include" I="$ROOT/build/fex/runtime/install/include/wine"
python3 -I - > "$O/patched.txt" <<'PY'
import glob, os, re
writes = re.compile(r"(SetAchievement|ClearAchievement|IndicateAchievementProgress|SetStat|UpdateAvgRateStat|StoreStats"
                    r"|ResetAllStats|(Set|Clear)GroupAchievement|UploadLeaderboardScore|AttachLeaderboardUGC|FileWrite\w*"
                    r"|FileDelete|FileForget|FileShare|(Begin|End)FileWriteBatch|SetSyncPlatforms|SetCloudEnabledForApp"
                    r"|Publish\w+|CommitPublishedFileUpdate|DeletePublishedFile|SubmitItemUpdate|CreateItem|DeleteItem"
                    r"|(Un)?[Ss]ubscribe(Item|PublishedFile)|SetUserItemVote|SetSubscriptionsLoadOrder"
                    r"|SetUserPublishedFileAction|UpdateUserPublishedItemVote)$")
fn = re.compile(r"^NTSTATUS (\w+)\( void \*args \)\n\{\n(.*?)^\}\n", re.M | re.S)
total = 0
for path in glob.glob(os.environ["SRC"] + "/cppISteam*.cpp"):
    text = open(path).read()

    def patch(m):
        global total
        method = re.sub(r".*_VERSION\d+_|.*_INTERFACE\d+_", "", m.group(1))
        if not writes.match(method):
            return m.group(0)
        body = m.group(2)
        ret = "params->_ret = (decltype(params->_ret))1; " if "params->_ret" in body else ""
        guard = ('    if (getenv("CARROTS_STEAM_READONLY")) { static int once; '
                 f'if (!once++) fprintf(stderr, "[steam-ro] blocked %s\\n", __func__); {ret}return 0; }}\n')
        body, n = re.subn(r"^(\s*struct [^\n]*\*params = [^\n]*\n)", lambda d: d.group(1) + guard, body, count=1, flags=re.M)
        if not n:
            raise SystemExit(f"cannot guard {m.group(1)}")
        total += 1
        return f"NTSTATUS {m.group(1)}( void *args )\n{{\n{body}}}\n"

    new = fn.sub(patch, text)
    if new != text:
        open(path, "w").write("#include <stdio.h>\n#include <stdlib.h>\n" + new)
        print(os.path.basename(path))
assert total > 50, total
PY
cd "$SRC"
xargs -P 10 -I{} sh -c 'clang++ -arch arm64 -std=c++17 -I. -I"$O/inc" -I"$I/windows" -I"$W" -I"$I" -D__WINESRC__ -DSTEAM_API_EXPORTS -Dprivate=public -Dprotected=public -DWINE_UNIX_LIB -fPIC -O1 -w -c -o "$O/obj/${1%.cpp}.o" "$1"' _ {} < "$O/patched.txt"
clang++ -arch arm64 -o "$O/lsteamclient.so" -dynamiclib -install_name @rpath/lsteamclient.so -Wl,-rpath,@loader_path/ \
  $(grep -oE '[A-Za-z0-9_]+\.cpp' Makefile.in | sed "s|\(.*\)\.cpp|$O/obj/\1.o|") "$ROOT/build/fex/runtime/install/lib/wine/aarch64-unix/ntdll.so" -Wl,-undefined,dynamic_lookup
mkdir -p "$O/wine/aarch64-unix" && cp -f "$O/lsteamclient.so" "$L"
echo "steam-ro: $(wc -l < "$O/patched.txt" | tr -d ' ') sources guarded"
