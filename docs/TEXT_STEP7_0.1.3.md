# RMM Flix 0.1.3 — Step 7 text and raster quality

## Findings and changes — every requested check

| Check | Finding | Change / proof |
|---|---|---|
| ASS resolution | The main overlay already used OSD width/height. A general low-resolution PlayRes mismatch was **not** the original cause. | All app-owned overlays now share a physical-pixel presentation layer. Their `res_x/res_y` equal actual `osd-dimensions`, including after resize/DPI notifications. At 2560×1440, every live overlay reported aligned. |
| Font size | Card titles were fixed at 13 px; metadata was often 10–11 px; row titles were 21 px. Larger windows did not make these readable. | Height-derived design unit, integer native font sizes, 17-unit body/card titles, 26-unit row titles, 56-unit hero title, 14-unit minimum. Caption/row spacing increased to fit. |
| Font/style | The main text helper inherited OSD styling, including a heavy outline. The comparison uses Segoe UI in **both** versions, matching the packaged config. | Explicit Segoe UI, regular/Bold selection, zero outline/shadow on panel text. No blur/edge-blur or fractional glyph scaling. Actual libass logs select `SegoeUI` and `SegoeUI-Bold`; Play's symbol falls back to Segoe UI Symbol. |
| Text over images | Card captions are below the bitmap, not over it. Hero backdrop text already has a baked left/bottom fade. | Kept captions outside posters and retained the baked dark hero fade. No extra outline is needed on these protected text backgrounds. |
| Contrast | Numerous muted grays and inherited styles made small text harder to read. | Nominal primary `#FFFFFF`, secondary `#B3B3B3`, page `#141414`; computed ratios **18.42:1** and **8.79:1**, both above 4.5:1. mpv's color-managed capture renders the nominal page as RGB(26,26,26); this is a renderer/output difference, not a claim of exact physical hex matching. |
| Posters/icons | A shared small poster size was stretched for larger hero/hover placements; main conversion used bicubic interpolation. | Per-item physical dimensions, Lanczos conversion from the original cached image, exact-area reductions from the larger cached master, native-size normal/hover variants, and whole-pixel bitmap placement. Vector icons are also rounded to physical pixels. An undersized/missing raster is not stretched while its replacement loads. |
| Hover zoom | Normal-sized cached bitmaps were enlarged by 1.08 at display time. | Cache normal + larger hover variants up front. Displayed bitmap width/height equal its actual BGRA dimensions, so no GPU stretching of the small cache is needed. |

### Font sizes (physical pixels)

| Role | 1080p | 1440p | 4K |
|---|---:|---:|---:|
| Body/card title | 17 | 23 | 34 |
| Row title | 26 | 35 | 52 |
| Hero title | 56 | 75 | 112 |
| Minimum metadata/label | 14 | 19 | 28 |

At 1440p the layout uses 1920×1080 **design units**, but the ASS PlayRes remains
2560×1440. Coordinates, vector paths and font sizes are converted to integer
physical pixels before libass renders. Mouse coordinates are converted in the
opposite direction; the design space is **not** a low-resolution ASS image
stretched to fit. `osd-dimensions` already contains device pixels, so applying
the Windows 125% factor again would incorrectly double-scale the interface.

## Screenshots and 100% crops

These are genuine mpv window-output captures at **2560×1440**, with Windows
reported DPI scale **1.25**. Both use the same isolated catalog and neutral
test-pattern posters. They show the application's actual ASS rendering, not a
design mockup or a user's private library. The before script is from commit
`ba79e6b`; both runs use Segoe UI and the same relevant window/OSD options.

[Full before](images/step7/before.png) · [Full after](images/step7/after.png)

Card title — native pixel crops, no resizing:

![Card title, before then after at 100%](images/step7/card-comparison.png)

Row title — native pixel crops, no resizing:

![Row title, before then after at 100%](images/step7/row-comparison.png)

The comparison labels are outside the original screenshot crops. Individual
unlabelled crops and capture dimension metadata are stored beside these files.

## Verification

- Node suite: **35 passed, 0 failed**.
- Lua parity/search, full LuaJIT syntax/URL checks: passed.
- New Lua pixel contracts: 1080p, 1440p and 4K sizing; resizing without repeated
  scaling; integer text/vector positioning; mouse alignment; simulated DPI
  factors 1, 1.25, 1.5 and 2 without multiplying physical coordinates twice.
- Actual 1440p input run:
  `click x=465 y=22.5 osd=2560x1440 ... hit=search ... draw=1920x1080 dpi=1.25`.
  Search/Back passed using physical mouse commands.
- Actual window transition **2560×1440 → 1360×800 → 2560×1440** passed, with
  overlay resolutions aligned after both changes.
- Actual worker + bundled mpv conversion passed: **800×1200** hover/master
  BGRA and **740×1110** exact-area normal BGRA, with exact byte lengths. This
  exercises the production conversion path, not the screenshot fixture server.
- Existing app checks passed: 14 clipboard smoke checks and 16 download/
  playback checks; UI self-test **203 PASS, 0 FAIL** at both test resolutions.
- C# 5 launcher compile and editor/whitespace checks passed.

The converted raster cache has a new `_px7_` filename namespace, leaving old
cache files alone rather than treating old bicubic conversions as new output.
The native image helper is retained only for original-image size identification;
its temporary 1px probe is never displayed. Packaging includes the new
[UI pixel adapter](../rmm-flix/scripts/ui_pixels.lua) and
[raster reducer](../rmm-flix/pixel_raster.mjs).

Reproduction:

```powershell
& packaging/out/work/RMMFlix/app/node/node.exe tests/render_capture.mjs after
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/crop_render_capture.ps1
& packaging/out/work/RMMFlix/app/node/node.exe tests/pixel_worker.mjs
& .venv/Scripts/python.exe tests/ui_pixels.py
```

Recreating a **before** capture requires the baseline script, not the current
renderer: pass its path as the third argument to `render_capture.mjs before`.

## Limits

1440p appearance and live resizing were observed through native mpv captures.
The capture helper for desktop windows was unavailable, so screenshots were
obtained with mpv's own `screenshot-to-file ... window` command. Physical mouse
hardware, a real multi-monitor DPI transition, and 4K appearance are
**NOT VERIFIED**; DPI/4K arithmetic was tested automatically. Raster sizing
cannot recover detail absent from an originally low-resolution source image.
No installer/release or GitHub upload was made in this step.
