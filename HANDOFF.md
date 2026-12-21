# HANDOFF · Mac ARM64 port · 2026-12-21

**OWNER goal:** "Actualiza mi Carrots y su port a mi ARM nativo por favor". Done and installed: build 27552034.

## Proof
| Command (from the repo root) | Expected |
|---|---|
| `bash native/macplayer/install.sh --check` | `installed = build 27552034` |
| `native/tools/airsync.sh upd && LAB=build/lab/upd native/air.sh --nosync t SCRIPT=update SECONDS_LIMIT=46` | in `build/testruns/air/upd-t/player.log`: `collector on`, `MenuScreen::dgp`, `gcstress ... collector disabled=0`, no exception |

`Startup.dylib` built from commit de8433e was byte-identical to the installed one. Later commits change only a comment in it.
Air, same script (runs `old-play1`, `upd-final1`): 40.8 fps old build, 40.6 new; same 104 + 15 NavMesh messages in both.

## Next action
The OWNER opens it on the Mac mini and plays. Not yet seen there: tests ran on the Air, longest run about 45 s.
Done when a session in `~/Library/Application Support/QuadrillionCarrots-Mac/sessions/` later than 2026-12-21 15:36 has no
exception in `Player.log`. Then ask him whether `aside/build-27417433` (3.4 GB, the way back) can go.

## Unknown
- Why an incremental collection during start frees live objects in 27552034. `native/macplayer/gcboot.h` avoids it, does not explain it.
  Seen: 7 of 7 starts fail without it (`MAC_GCBOOT=0`); fine with `GC_DISABLE_INCREMENTAL=1` or with the first stack walk slowed by 300 ms.
  The walk returns the same limits either way, and the old build starts fine with the short walk (its own Startup, 2 of 2).
- Lifting the same DLL on the Air and on the mini differed by 247 instructions; 14 blocks were only in the mini's map. The build used the
  union of both maps, so rerunning daisy64 on one Mac may not give the same `m5a_map`. Use one Mac, or merge the maps.

## Traps
- Never open the game visibly on the mini. Never point a test at the Library save. The game's own Air lab is `~/RE-CARROTS/build/macplayer`: leave it.
- Obfuscated names change with every build. `drive.m` now says so; before, a missing method crashed the game.
- Enter and clicks do not leave the menu in the off-screen lab, in the old build either: use `continue`.
- Unity's Mac player came from https://download.unity3d.com/download_unity/34837772f4f8/MacEditorTargetInstaller/ (IL2CPP support), now in `build/unity-mac`.

## Not requested
- Compile only what changed: 96.8% of functions are identical between builds once addresses are normalised (`build/delta/result.txt`). Not built.
- The repo has no remote: its commits exist only on this disk image.
