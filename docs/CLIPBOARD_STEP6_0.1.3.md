# RMM Flix 0.1.3 — Step 6 Copy link

## Investigation

Lua previously passed clipboard text to a PowerShell script as an argument.
The popup displayed only 85 URL characters, direct-file clicks required a
second confirmation, and the close timer could act on whichever copy dialog
happened to be open rather than the dialog that initiated the operation.

## Changes

- [clipboard.mjs](../rmm-flix/clipboard.mjs) implements clipboard operations
  behind the existing worker's guarded, JSON-only `POST /clipboard {text}`.
  The worker validates direct HTTP gateway file links, encodes individual path
  segments, preserves existing percent encoding without double encoding, and
  returns the exact copied text. Multiple URLs are separated by CRLF.
- PowerShell receives a constant `-Command` program; text is written to stdin
  as UTF-8. No URL or title is interpolated into executable code or argv.
  Requests are serialized so an older, slower operation cannot overwrite a
  newer clipboard request. The obsolete clipboard branch was removed from
  the still-used directory-creation bridge.
- A direct file's Copy action now copies immediately. Folder actions retain a
  paginated chooser with **Copy all links**. The preview does not truncate URL
  data: long text is wrapped and paginated, preserving every byte. The copy
  chooser uses three rows per page to leave room for its URL preview.
- Success displays **✓ Copied!** and starts a two-second timer. Escape works
  through the common navigation stack. Timers/callbacks are tied to their
  originating modal, cannot close a newer dialog, and errors remain visible
  without displaying success. File selection is held while a copy is pending.
- Packaging and launcher validation include the new module. No release or
  public upload is part of this step.

## Proof

- Node suite: **32 passed, 0 failed**. Tests cover special-character URL
  encoding, existing encoded paths, multi-link line endings, invalid links,
  stdin-only data transport, errors, serialized request order and HTTP guard
  rejection of browser/non-JSON calls.
- Lua parity/search checks and full LuaJIT syntax/URL encoding checks passed.
  C# 5 launcher compile passed; editor diagnostics and whitespace checks passed.
- `node tests/browse_player.mjs --clipboard`: **14 smoke checks passed** with
  actual mpv, packaged config/uosc/thumbfast, the real worker, and a fake
  gateway. These include immediate clipboard success from the card button,
  automatic popup close, reopening/copying and Escape close.
- `rmm-selftest all`: **203 PASS, 0 FAIL** at both 1360×800 and 2560×1440.
  Added cases cover lossless long-link paging, success/failure state, timer
  identity, immediate direct-file copying, and folder Copy-all dispatch.

### Actual Windows clipboard and browser paste

The opt-in [clipboard_live.mjs](../tests/clipboard_live.mjs) posted a file URL
whose title is **A & B's বাংলা É Movie.mp4**. Reading back the real Windows
clipboard matched the returned percent-encoded URL exactly. The test URL was
then pasted with **Ctrl+V** into the browser's test textarea, without typing or
injecting the URL. Clicking **Open copied link** navigated to that URL and
displayed:

```text
Clipboard link opened
A & B's বাংলা É Movie.mp4
```

The temporary server was stopped after verification. The ignored
`packaging/out/clipboard-ready.json` records `clipboardRoundTrip: PASS` and
`browserPasteVerified: true`; app traces are in `packaging/out/rmm-step6.log`.
The browser fixture verifies URL/clipboard interoperability, not video decoding.

Reproduction (clipboard smoke/live runs intentionally replace clipboard text):

```powershell
& packaging/out/work/RMMFlix/app/node/node.exe --test tests/*.test.mjs
& packaging/out/work/RMMFlix/app/node/node.exe tests/browse_player.mjs --clipboard
& packaging/out/work/RMMFlix/app/node/node.exe tests/clipboard_live.mjs --serve
```

## Verification limit

The browser paste/open was observed. mpv's popup behavior was verified through
its real input path and state checks, but its visual appearance and physical
mouse operation remain **NOT VERIFIED**; no app screenshot is claimed.
