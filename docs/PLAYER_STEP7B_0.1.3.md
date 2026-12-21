# Step 7b — standard playback screen (0.1.3 source)

Date: 2026-12-20. Baseline: `b59d89d`. This step does not build an installer,
publish a release, or push GitHub. Existing package outputs are not updated.

## Findings and changes

| Finding | Change | Evidence |
| --- | --- | --- |
| Windowed title bar permanently reserved 40 design units above video | Overlay-only Back/title, revealed on actual movement, hidden after 3 s | Native before/after images; zero video margin; timed title check |
| Fixed uosc sizes plus independent OS DPI/fullscreen multipliers | Height / 1080 scaling, cancelling OS DPI once in both modes; larger readable controls/fonts | Actual uosc computed scale/font measured inside running uosc at both sizes and after resize |
| uosc runtime options callback did not recompute `state.scale` | One dated source line calls `update_display_dimensions()` | [Complete build-time patch](../packaging/patch-uosc.ps1); live resize assertions |
| OSD margin changes also notify the size observer | Update options only when values differ, avoiding unnecessary control rebuilds | Production-Lua no-op notification test and live resize checks |
| thumbfast disables HTTP previews by default | [Gateway preview configuration](../packaging/config/thumbfast.conf); launcher passes the actual mpv executable path | Local seek hover generated BGRA preview; real gateway seek hover generated preview too |
| Five-second arrow seeks and inconsistent Back behavior | Ten-second exact seeks; Esc/Backspace/visible Back share one policy | Real keyboard playback checks and production-Lua policy tests |
| No playback appearance preferences/menu or consolidated help | Subtitle size/position/delay saved in app data; J menu, L/C audio, Ctrl+J Downloads; ?/F1 help | Native help captures; settings apply/save/next-file checks |
| No normal-window position persistence | C# 5 launcher saves/restores the player's own normal bounds, skipping minimized/maximized/fullscreen rectangles and off-screen saved windows | Actual mpv process restart test at Windows 125% DPI |

Playback policy is in [player_ui.lua](../rmm-flix/scripts/player_ui.lua), loaded
by the existing library script without adding main-chunk locals. Existing
episode queueing, language preferences, gateway subtitle discovery, and worker
download ownership are retained.

### Appearance and keys

uosc keeps RMM red with dark button backplates. Controls include play/pause,
previous/next episode, subtitle tracks/appearance, audio tracks, speed and
fullscreen; timeline shows elapsed/total and thumbnail preview; the right-side
volume slider flashes on volume changes. Native subtitle size is based on 46 px
at 1080p (mpv uses a 720-line font reference, hence `sub-scale=2/3`). Segoe UI
Semibold, white, black outline, small shadow and 40-unit bottom margin are applied.
Menus provide larger/smaller subtitles and bottom/raised/top position; z/x adjust
and save delay. OSD uses the same font with a short ASS fade. Volume starts at
100, clamps to 130, changes by five with wheel/up/down, and flashes for 1.4 s plus
uosc's 0.1 s fade. Video keeps its aspect ratio with no added player border or
panscan. Cursor autohide is 2 s.

Space pauses; Left/Right seek 10 s; Up/Down/wheel change volume; F or double-click
toggles fullscreen; M mutes; N/P switch episodes; S screenshots; brackets change
speed; J opens subtitle settings/tracks; V toggles subtitles; L/C cycle audio;
I shows stats; Esc/Backspace return to library. **Ctrl+J opens Downloads while
playing; J still opens Downloads in the library.** Existing Shift+arrows (30 s),
Enter (fullscreen), and Home (restart) remain.

Back prompts only for an eligible unsaved resume position or an unfinished
download. Confirm saves progress before stopping; cancellation leaves playback
running; downloads remain owned by the worker. A position saved for a different
title never counts as the current title's saved position. Menus close on Esc
without immediately stopping playback.

## Native before / after screenshots

These are mpv `screenshot-to-file ... window` captures, not mockups or resized
desktop screenshots. Actual OSD dimensions are asserted. A generated 1280x720
test pattern and authored SRT are used, with identical source frames for both
versions. 1080p is a borderless 1920x1080 client; 1440p is fullscreen on the
2560x1440 monitor. Baseline source/config are extracted from `b59d89d` by the test.
The picture geometry difference in the baseline is the reserved title margin.

| Client size | Before | After |
| --- | --- | --- |
| 1920×1080 | [Before](images/step7b/before-1920x1080.png) | [After](images/step7b/after-1920x1080.png) |
| 2560×1440 | [Before](images/step7b/before-2560x1440.png) | [After](images/step7b/after-2560x1440.png) |

Additional captures: [1080p help](images/step7b/after-1920x1080-help.png),
[1440p help](images/step7b/after-2560x1440-help.png),
[1080p preview](images/step7b/after-1920x1080-thumbnail.png),
[1440p preview](images/step7b/after-2560x1440-thumbnail.png).
The [1080p results](images/step7b/after-1920x1080.json) and
[1440p results](images/step7b/after-2560x1440.json) retain all assertions.

## Observed media and tests

| File case | What actually ran | Observed |
| --- | --- | --- |
| Embedded-subtitle MKV | Authored 16 s H.264 MKV with embedded SRT | Video rendered; embedded track selected; styled subtitle visible at both sizes |
| MP4 without subtitles | Same video, no subtitle track or matching sidecar | Video rendered; zero subtitle tracks at both sizes |
| Episode with external SRT | Local `episode.mp4` beside `episode.srt` | mpv found the external track; subtitle rendered at both sizes |
| Real gateway MKV | First MKV in `.7` English Movies / (2026) / 18th Rose folder | D3D11/NV12 1280x720 video, playback advanced to 4.4 s, 42 embedded subtitle tracks; real seek hover produced a thumbnail |

The live check streams a short sample with a 4 MiB main demuxer cache and does
not download the movie or publish its frames. Authored fixtures use null audio;
audible hardware output is not claimed.

The following real-mpv checks passed **at both resolutions (22/22 each)**:

```text
PASS native requested client dimensions
PASS no extra top margin
PASS volume limit
PASS subtitle font
PASS subtitle size
PASS embedded MKV subtitle selected
PASS uosc scale
PASS uosc minimum text
PASS seek hover produces thumbnail
PASS volume step
PASS Esc closes help without stopping
PASS MP4 without subtitles
PASS external same-folder SRT
PASS subtitle setting applied
PASS subtitle setting next video
PASS subtitle settings saved
PASS volume fades within 1.5 seconds
PASS live resize 1360x800
PASS live resize restored
PASS title hides after three seconds
PASS controls release after three seconds
PASS Backspace stops and returns
```

Also passed:

- 35/35 Node tests (browse, downloads, clipboard, guard, poster pixels).
- Existing 203/203 UI self-tests at each resolution, plus 16 real worker/UI
  checks including playback continuing with a concurrent transfer (Ctrl+J).
- LuaJIT whole-script compilation, gateway parity, search core, pixel tests.
- Production-Lua confirmation tests: clean/dirty/per-title saved positions,
  confirm/cancel, unfinished downloads, scaling, unrelated option preservation,
  and removal of playback bindings when returning to library.
- C# 5 compiler and actual two-process save/restore of window size/position.
- Editor diagnostics and Git whitespace checks.

Reproduce from the repository root:

```powershell
& packaging/out/work/RMMFlix/app/node/node.exe tests/player_capture.mjs before
& packaging/out/work/RMMFlix/app/node/node.exe tests/player_capture.mjs after
& packaging/out/work/RMMFlix/app/node/node.exe tests/player_gateway.mjs
& packaging/out/work/RMMFlix/app/node/node.exe tests/browse_player.mjs --downloads
& packaging/out/work/RMMFlix/app/node/node.exe --test tests/*.test.mjs
& .venv/Scripts/python.exe tests/player_policy.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/player_window.ps1
```

Capture fixtures require the installed ffmpeg executable. Scratch data is
isolated in temporary directories; no credentials are added to test files.

## NOT VERIFIED / remaining acceptance checks

- A **real gateway MP4 without subtitles** and a **real gateway episode with
  an external SRT in its folder** were not located in the bounded directory
  checks. Those two media cases passed locally, not over the gateway. Gateway
  same-folder subtitle discovery therefore remains NOT VERIFIED in this step.
- 4K appearance, physical mouse hardware, multi-monitor DPI transitions and
  multi-monitor window restore remain NOT VERIFIED. Native 1080p/1440p rendering,
  same-monitor resize/restore, and programmatic mouse hit/hover inputs were tested.
- Every shortcut is configured and the help screen was observed, but hardware
  testing of every shortcut, audible track output and subtitle timing against
  dialogue are not claimed. The confirmation policy is tested in production Lua;
  a dirty real gateway resume confirmation was not manually exercised.
- No new installer/EXE or GitHub release is produced by this step.
