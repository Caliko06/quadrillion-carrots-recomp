# Installing Quadrillion Carrots on Apple Silicon

Self-contained build, no Steam, no game copy, no network needed to play. Full details and build notes are in the [README](../README.md).

## Requirements

- Apple Silicon Mac (M1 or newer, tested on M4 and M5), macOS 14+
- ~6 GB free disk while installing (DMG ~1.4 GB, app ~3.4 GB)
- 16 GB RAM recommended; 8 GB works with the low-memory tier but swaps

## One-liner

```sh
curl -fsSL https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest/download/install.sh | bash
```

Downloads the DMG from the latest release, checks its SHA-256 against `SHA256SUMS`, installs the app to `/Applications` or `~/Applications`, removes quarantine and opens it. No sudo, no admin password. Script source: [`native/install_release.sh`](../native/install_release.sh), also attached to the release as `install.sh`.

## Manual DMG

Grab [QuadrillionCarrots-macOS-arm64.dmg](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest/download/QuadrillionCarrots-macOS-arm64.dmg), open it, drag the app to Applications (or `~/Applications`) and open it.

No paid Apple Developer ID here, so it's ad-hoc signed and a browser download gets the Gatekeeper warning the first time:

1. Click **Done** (not Move to Trash).
2. System Settings > Privacy & Security > Security > **Open Anyway**.
3. Confirm **Open**, then password or Touch ID.

Once per copy. On macOS 15+ right-click > Open no longer works.

## Saves and uninstall

- Saves, logs and learned shaders: `~/Library/Application Support/QuadrillionCarrots-Mac`
- Session recording is off by default (`MAC_RECORD=1` to turn it on)
- Uninstall: drag the app to Trash. To wipe saves/logs too: `rm -rf ~/Library/Application\ Support/QuadrillionCarrots-Mac`

## Verify (optional)

```sh
shasum -a 256 ~/Downloads/QuadrillionCarrots-macOS-arm64.dmg
```

Compare with the `SHA256SUMS` asset on the [release](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest). Current DMG: `803e7d55eb42496310dcccd27734a8c0408d0ae6d9ce08726f1c110440d886a3`.
