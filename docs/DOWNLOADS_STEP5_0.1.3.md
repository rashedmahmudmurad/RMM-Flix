# RMM Flix 0.1.3 — Step 5 downloads

## Investigation

The prior UI wrote JSON command files and watched a queue file, while a separate
helper used curl for data transfers. There was no guarded HTTP download API.
Selecting another file could replace the clicked video's selection, and the
destination control was a text prompt rather than a native folder picker.

The portal `.4` timed out, but a subsequent check reached all four media-server
roots and their category links. A real file download was therefore possible;
the earlier portal timeout did not establish that the entire gateway was down.

## Changes

- [downloads.mjs](../rmm-flix/downloads.mjs) now uses fetch streams, persistent
  partial files, Content-Length/Content-Range checks and HTTP Range/If-Range
  resume. Ignored Range requests restart safely; changed validators discard
  stale partial data. A stalled connection releases its slot with an error.
- [tmdb_worker.mjs](../rmm-flix/tmdb_worker.mjs) owns the queue after successfully
  binding its existing loopback port. The launcher no longer starts a second
  queue writer. Its existing Origin, Host, Fetch-Site, JSON and body-size guard
  is unchanged.
- API: `POST /download/start {url,name,dir}`, `GET /download/list`, and
  `POST /download/pause|resume|cancel|open {id}`. Auxiliary guarded endpoints
  supply file choices, size probes and the folder picker. Responses are JSON.
- Only HTTP URLs on `172.16.50.x` are accepted, including every redirect hop.
  Loopback file sources require the existing explicit test guard and fixture
  gateway configuration. Invalid credentials-in-URL and non-HTTP schemes are
  rejected.
- Filenames remove separators, `..`, Windows-reserved names, forbidden/control
  characters and trailing dots/spaces, with a 150-character limit. Destinations
  remain inside the selected canonical folder. Duplicate names receive a
  suffix. Completed files are published exclusively using a hard link or
  exclusive copy, then the partial is removed: this deliberately avoids the
  overwrite behavior of rename on some platforms.
- Free space is checked against remaining bytes, reserving known remaining
  bytes of other active downloads on the same volume. Unknown-length streams
  are checked while writing. At most two transfers run. Queue state is written
  atomically in the existing app-data folder, and actual partial-file size is
  used after a process restart.
- The Lua UI now polls the HTTP API for progress, speed, ETA and terminal-state
  toasts. File checkboxes retain the clicked file as the initial selection;
  selected batches enqueue sequentially without spawning a process per file at
  once. Cancel, Pause/Resume, Open folder and local-media Play use the queue.
  **J** also opens Downloads during playback without stopping playback.
- [download-folder.ps1](../rmm-flix/scripts/download-folder.ps1) displays the
  native Windows folder chooser. Its initial path is an argv value, never
  interpolated code. The script is included in packaging and launcher checks.

## Automated and running-app proof

- Node worker syntax checks: passed.
- `node --test tests/*.test.mjs`: **28 passed, 0 failed**.
- Added coverage: exact streamed bytes; pause/resume and Range; cancellation;
  a real worker-process kill/restart; two-transfer limit; filename/host/path
  guards; low disk space; stalled streams; ignored/invalid Range; changed source
  validators; HEAD-unsupported/unknown-size servers; redirects and no overwrite.
- Lua parity, search-core and full LuaJIT compilation/direct-URL checks: passed.
- C# 5/.NET Framework launcher compile with empty test credentials: passed.
  PowerShell folder-picker parsing: passed. No installer was published.
- `node tests/browse_player.mjs --downloads` runs mpv with packaged config,
  uosc/thumbfast, the current Lua script and the actual loopback worker. It
  uses an isolated fake gateway and profile. **16 smoke checks passed**,
  including the video/subtitle checkbox chooser, both exact downloaded files,
  local media playback, J opening Downloads during playback, and a third
  transfer started after playback began and completed while playback continued.
  The playback fixture is a valid silent WAV, not a downloaded executable.
- UI self-test: **199 PASS, 0 FAIL** at both 1360×800 and 2560×1440.

The app run exposed a prior Browse Info-popup error: its handler supplied only
an item index, leaving the popup anchor coordinates nil. The handler now passes
the actual hit rectangle. The self-test calculates its popup rectangle, and
the app smoke test fails on any logged handler error. The smoke test also waits
for UI/window readiness and playback evidence instead of using wall-clock time
to insert a background download into the jobs list.

Runtime log: `packaging/out/rmm-step5.log` (ignored). Reproduction commands:

```powershell
& packaging/out/work/RMMFlix/app/node/node.exe --test tests/*.test.mjs
& packaging/out/work/RMMFlix/app/node/node.exe tests/browse_player.mjs --downloads
```

## Real gateway proof

The guarded API downloaded the small real gateway poster `a_AL_.jpg` from the
first English Movies/(2026) title folder. It was saved, not executed:

| Check | Result |
|---|---:|
| Server Content-Length | 149,013 bytes |
| Actual saved file | 149,013 bytes |
| Queue state | completed |

Destination: `%USERPROFILE%\Downloads\RMM Flix\RMM-Flix-Step5-gateway-sample.jpg`.
The ignored `packaging/out/step5-live/proof.json` records the URL and actual
path. The opt-in [download_live.mjs](../tests/download_live.mjs) reproduces this
check, refuses files larger than 2 MiB, and never executes the result. It is
not run by the offline test suite.

## Verification limits

Physical mouse input, screenshot appearance, the native folder picker's display
and Explorer's visible result are **NOT VERIFIED**. Native-dialog code was
parsed and the launcher compiled; that is not a claim of visual verification.
The real download check used a small image, not an entire feature-length video.
Step 6 clipboard work and public release/upload have not been started.
