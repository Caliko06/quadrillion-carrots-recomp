#!/bin/bash
# Fetch the official Unity 6000.6.11f1 macOS ARM64 player (IL2CPP module) from Unity's CDN and install its
# non-development UnityPlayer.app at build/unity-mac/macos_arm64_player_nondevelopment_il2cpp/UnityPlayer.app.
# No Unity Hub or Editor login is needed; the package is public and signed by Unity.
set -euo pipefail
R="$(cd "$(dirname "$0")/../.." && pwd)"
D="$R/build/unity-mac/macos_arm64_player_nondevelopment_il2cpp"
if [ -d "$D/UnityPlayer.app" ]; then echo "Unity player already at ${D#"$R"/}"; exit 0; fi
[ "$(uname -s)" = Darwin ] || { echo "get_unity_player.sh: needs macOS (pkgutil/ditto)" >&2; exit 1; }
URL="https://download.unity3d.com/download_unity/34837772f4f8/MacEditorTargetInstaller/UnitySetup-Mac-IL2CPP-Support-for-Editor-6000.6.11f1.pkg"
SHA="933cc1c386c644878000d7e1f6c49c19841c69aee61b2cbab81172c8dfc481ad"
W="$R/build/downloads"; mkdir -p "$W"
PKG="$W/UnitySetup-Mac-IL2CPP-Support-for-Editor-6000.6.11f1.pkg"
if [ ! -f "$PKG" ] || [ "$(shasum -a 256 "$PKG" | cut -d' ' -f1)" != "$SHA" ]; then
  echo "get_unity_player: downloading Unity 6000.6.11f1 Mac IL2CPP module (~756 MB)..."
  curl -fL --retry 3 --retry-delay 2 -C - -o "$PKG.part" "$URL"
  [ "$(shasum -a 256 "$PKG.part" | cut -d' ' -f1)" = "$SHA" ] || { echo "get_unity_player: sha256 mismatch for $PKG.part" >&2; exit 1; }
  mv "$PKG.part" "$PKG"
fi
T="$(mktemp -d "${TMPDIR:-/tmp}/unity-pkg.XXXXXX")"
trap 'rm -rf "$T"' EXIT
echo "get_unity_player: extracting..."
pkgutil --expand-full "$PKG" "$T/expanded"
APP="$(find "$T/expanded" -type d -path '*/Variations/macos_arm64_player_nondevelopment_il2cpp/UnityPlayer.app' | head -1)"
[ -n "$APP" ] || { echo "get_unity_player: UnityPlayer.app not found in package" >&2; exit 1; }
mkdir -p "$D"; rm -rf "$D/UnityPlayer.app"
ditto "$APP" "$D/UnityPlayer.app"
echo "get_unity_player: installed ${D#"$R"/}/UnityPlayer.app"
