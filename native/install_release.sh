#!/bin/bash
# One-command install of the prebuilt Quadrillion Carrots app for Apple Silicon Macs.
#
#   curl -fsSL https://raw.githubusercontent.com/Caliko06/quadrillion-carrots-recomp/main/native/install_release.sh | bash
#
# Downloads the release DMG with curl (so macOS does not attach a quarantine flag), checks its
# SHA-256, copies "Quadrillion Carrots.app" to /Applications (or ~/Applications when that is not
# writable), removes any quarantine attribute and opens the game. No repo, game/ folder, Steam,
# account, network service at play time, Xcode or Homebrew is needed.
#
# Env overrides: CARROTS_RELEASE_URL, CARROTS_SHA256_URL, CARROTS_INSTALL_DIR, CARROTS_NO_OPEN=1
set -euo pipefail

REPO="Caliko06/quadrillion-carrots-recomp"
NAME="QuadrillionCarrots-macOS-arm64.dmg"
URL="${CARROTS_RELEASE_URL:-https://github.com/$REPO/releases/latest/download/$NAME}"
SUMS_URL="${CARROTS_SHA256_URL:-https://github.com/$REPO/releases/latest/download/SHA256SUMS}"
APP_NAME="Quadrillion Carrots.app"

say() { printf 'carrots-install: %s\n' "$*"; }
die() { printf 'carrots-install: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "this installer is for macOS"
[ "$(uname -m)" = "arm64" ] || die "this build needs an Apple Silicon Mac (arm64)"
osver=$(sw_vers -productVersion 2>/dev/null || echo 0)
osmajor=${osver%%.*}
[ "${osmajor:-0}" -ge 14 ] || die "macOS 14 or newer is required (found $osver)"

if pgrep -x UnityPlayer >/dev/null 2>&1; then
    die "the game is open; quit it and run this again"
fi

if [ -n "${CARROTS_INSTALL_DIR:-}" ]; then
    DEST_DIR="$CARROTS_INSTALL_DIR"
elif [ -w /Applications ]; then
    DEST_DIR=/Applications
else
    DEST_DIR="$HOME/Applications"
fi
DEST="$DEST_DIR/$APP_NAME"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/carrots-install.XXXXXX")
MNT="$TMP/mnt"
DMG="$TMP/$NAME"
mounted=0
cleanup() {
    if [ "$mounted" = 1 ]; then hdiutil detach "$MNT" >/dev/null 2>&1 || true; fi
    rm -rf "$TMP"
}
trap cleanup EXIT

say "downloading $NAME (about 1.5 GB)..."
curl -fL --retry 3 --retry-delay 2 -o "$DMG" "$URL" || die "download failed: $URL"
curl -fsSL --retry 3 -o "$TMP/SHA256SUMS" "$SUMS_URL" || die "could not download SHA256SUMS: $SUMS_URL"

expected=$(awk -v n="$NAME" '$2 == n || $2 == "*" n { print $1; exit }' "$TMP/SHA256SUMS")
[ -n "$expected" ] || die "SHA256SUMS has no entry for $NAME"
actual=$(shasum -a 256 "$DMG" | awk '{print $1}')
[ "$actual" = "$expected" ] || die "SHA-256 mismatch for $NAME (got $actual, expected $expected)"
say "checksum OK"

mkdir -p "$MNT"
hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" >/dev/null || die "could not mount the DMG"
mounted=1
SRC="$MNT/$APP_NAME"
[ -d "$SRC" ] || die "the DMG does not contain $APP_NAME"

mkdir -p "$DEST_DIR"
STAGE="$DEST_DIR/.$APP_NAME.installing.$$"
rm -rf "$STAGE"
ditto "$SRC" "$STAGE" || { rm -rf "$STAGE"; die "copy to $DEST_DIR failed"; }
hdiutil detach "$MNT" >/dev/null 2>&1 || true
mounted=0

codesign --verify --deep --strict "$STAGE" >/dev/null 2>&1 || { rm -rf "$STAGE"; die "copied app failed signature verification"; }
rm -rf "$DEST"
mv "$STAGE" "$DEST"
xattr -dr com.apple.quarantine "$DEST" >/dev/null 2>&1 || true

say "installed at $DEST"
if [ "${CARROTS_NO_OPEN:-0}" = "1" ]; then
    say "CARROTS_NO_OPEN=1: not opening"
else
    open "$DEST"
    say "launched"
fi
