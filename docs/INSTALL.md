# Install Quadrillion Carrots on Apple Silicon

End-user guide for the prebuilt game app. For building from source, see the [README](../README.md#from-a-fresh-clone).

## Requirements

- Apple Silicon Mac (M1 or newer; tested on M4 and M5) on macOS 14 or later. Intel Macs are not supported.
- About 6 GB free disk space during install (1.5 GB DMG plus 3.5 GB app; delete the DMG afterward). The installed app is about 3.5 GB.
- 8 GB RAM works with the low-memory tier, but the game will swap: the measured world footprint was 8.5 GB on a 16 GB M4. Render size is capped at 1920 on M4, 1600 on base M2, and 1280 on base M1 and machines with 9 GB or less. 16 GB is recommended.
- No Steam, account, network connection, Xcode, or Homebrew for players.

## Option A: one-line installer (recommended)

Open Terminal (`Cmd+Space`, type `Terminal`, press Return) and run:

```sh
curl -fsSL https://raw.githubusercontent.com/Caliko06/quadrillion-carrots-recomp/main/native/install_release.sh | bash
```

To copy the command on GitHub, use the copy button on the code block. The script:

1. Downloads `QuadrillionCarrots-macOS-arm64.dmg` from the [latest release](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest) using `curl`.
2. Verifies the DMG against `SHA256SUMS`.
3. Installs `Quadrillion Carrots.app` to `/Applications` or `~/Applications`.
4. Removes the quarantine attribute.
5. Opens the game.

Because the DMG is downloaded with `curl` and not through a browser, the Gatekeeper warning does not appear, and the game opens when installation finishes.

## Option B: DMG drag

Direct link: [QuadrillionCarrots-macOS-arm64.dmg](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest/download/QuadrillionCarrots-macOS-arm64.dmg) (also under Assets on the [latest release](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest)).

1. Click the DMG link to download it.
2. Open the downloaded DMG and drag **Quadrillion Carrots** onto the **Applications** folder. If you are not an administrator, drag it to `~/Applications` (or run it from Downloads) instead.
3. Open **Quadrillion Carrots** from Applications.

On first launch from a browser download, macOS blocks the app because it is ad-hoc signed, not notarized by Apple, and there is no Apple Developer ID. To allow it:

1. In the warning dialog, click **Done** (not **Move to Trash**).
2. Open **System Settings > Privacy & Security**.
3. Scroll to **Security** and click **Open Anyway**.
4. Confirm **Open**, then authenticate with Touch ID or your password.

On macOS 15 and later, right-click > Open no longer bypasses this. It is needed once per copy. The DMG includes the same steps in `COMO ABRIR.txt`, in Spanish and English.

## Click count

Clicks are physical mouse clicks, starting with the browser already on this README or the latest release page.

| Route | Clicks | Extra | Gatekeeper dialog on first launch |
|---|---|---|---|
| Option A: curl installer | 1 to 3 | None | No |
| Option B: DMG drag | 14 to 15 | Touch ID or password once | Yes |

Option A breakdown: copy the command (1), open Terminal (0 via Spotlight, 1 from the Dock), paste and press Return. It is 1 click via Spotlight with the code block copy button, 2 if Terminal is opened from the Dock, and up to 3 if you select the command by hand or click into Terminal to paste.

Option B breakdown: download link (1), open Downloads (1), open the DMG (2), drag the app to Applications (1), open Applications (1), open the app (2), dismiss the warning (1), Apple menu (1), System Settings (1), Privacy & Security (1), Open Anyway (1), confirm Open Anyway (1), Open (1). The total drops by one click if System Settings is already open, and by one more if a double-click is counted as one action.

## First run, saves, and offline use

- Saves, logs, and learned shaders go to `~/Library/Application Support/QuadrillionCarrots-Mac`. Session recording is off by default; set `MAC_RECORD=1` to opt in.
- The game runs offline. The in-process Steam layer is local only: no achievements, cloud saves, or online features.
- First launch hitches: 3 to 4 seconds of accumulated main-thread stalls in the first 22 seconds, with individual frames of 0.2 to 0.9 seconds (pipeline archive loading, audio decode, first NavMesh spawn). See [Results](../README.md#results).
- Game build: 27552034.

## Verify the DMG yourself (optional)

If you downloaded the DMG in a browser, compare its checksum with the release's `SHA256SUMS` asset:

```sh
shasum -a 256 ~/Downloads/QuadrillionCarrots-macOS-arm64.dmg
```

Release assets: [QuadrillionCarrots-macOS-arm64.dmg](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest/download/QuadrillionCarrots-macOS-arm64.dmg), [SHA256SUMS](https://github.com/Caliko06/quadrillion-carrots-recomp/releases/latest/download/SHA256SUMS).

## Troubleshooting

- **macOS will not open the app:** use **System Settings > Privacy & Security > Open Anyway** as described in Option B. Do not disable Gatekeeper globally.
- **The DMG will not mount or its checksum does not match:** delete it and download it again from the release.
- **Where did Option A install the app?** Check `/Applications/Quadrillion Carrots.app`, then `~/Applications/Quadrillion Carrots.app`.
- **The game stutters at the start or on 8 GB RAM:** see the measured limits in [Results](../README.md#results) and the memory notes above.
- **No achievements or cloud saves:** expected. The Steam layer is local only and no network is used.

## Uninstall

1. Quit the game, then drag `/Applications/Quadrillion Carrots.app` to the Trash (or `~/Applications/Quadrillion Carrots.app` if that is where it was installed).
2. Optional, to also remove saves, logs, and caches:

```sh
rm -rf ~/Library/Application\ Support/QuadrillionCarrots-Mac
```
