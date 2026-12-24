#!/bin/sh
# build/symbols/{UnityPlayer.sym,crt.txt} from the game in game/ and Unity's public symbol server. native/build.sh
# uses crt.txt, profiles use UnityPlayer.sym. Needs llvm (brew install llvm) and python3 with capstone.
set -eu
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/build/symbols"; mkdir -p "$S"
V="$R/build/shaders/venv/bin"; [ -x "$V/python" ] && { PATH="$V:$PATH"; export PATH; }
LLVM="${LLVM:-/opt/homebrew/opt/llvm/bin}"
# the PDB name and id of this UnityPlayer.dll, from its debug directory
U="$(python3 -I -B - "$R/game/UnityPlayer.dll" <<'PY'
import re, sys, uuid
b = open(sys.argv[1], 'rb').read(); i = b.index(b'RSDS'); g = uuid.UUID(bytes_le=b[i + 4:i + 20]); age = int.from_bytes(b[i + 20:i + 24], 'little')
n = re.split(rb'[\\/]', b[i + 24:b.index(b'\0', i + 24)])[-1].decode()
print(f'{n}/{g.hex.upper()}{age:X}/{n}')
PY
)"
[ -s "$S/UnityPlayer.pdb" ] || curl -fsSL -o "$S/UnityPlayer.pdb" "http://symbolserver.unity3d.com/$U"
"$LLVM/llvm-pdbutil" dump --publics "$S/UnityPlayer.pdb" > "$S/publics.txt"
PATH="$LLVM:$PATH" python3 -I -B "$R/native/tools/pdbsym.py" "$S/publics.txt" "$R/game/UnityPlayer.dll" "$S/UnityPlayer.sym"
rm "$S/publics.txt"
python3 -I -B "$R/native/tools/crtfind.py" "$S/UnityPlayer.sym" "$R/game/UnityPlayer.dll" "$R/game/GameAssembly.dll" "$R/game/baselib.dll" > "$S/crt.txt"
echo "$(wc -l < "$S/crt.txt" | tr -d ' ') C library copies -> $S/crt.txt"
