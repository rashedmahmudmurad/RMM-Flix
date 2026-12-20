# RMM Flix 0.1.3 — Step 4 folder browsing

## Investigation

The original folder loader synchronously ran curl on the Lua/UI thread, parsed
only directory/video/subtitle/image links, and had no portal categories,
folder-local filter, or pagination. The existing Home categories were catalog
rows rather than the gateway's directory tree.

The real portal `http://172.16.50.4/index.html` timed out on this machine
(`curl: (28) Connection timed out after 3011 milliseconds`). No claims about
the gateway's current folder names or its live artwork are verified.

## Implementation

- [browse.mjs](../rmm-flix/browse.mjs) discovers portal links and the four server
  roots `.7`, `.10`, `.12`, `.14`. Categories are saved under the per-user cache,
  reused for five minutes, and retained offline. The fallback keeps the five
  main category buttons and the four server roots; it does not invent unknown
  directory paths.
- The existing loopback worker exposes `GET /browse/categories` and JSON-only
  `POST /browse/list`. Both retain its request guard. Listing fetches and
  redirects stay on the gateway's HTTP network; loopback fixtures require the
  existing test guard and fixture gateway setting.
- Home has Movies, TV Series, Games, Software, Other FTP and Browse-all tiles.
  Browse lists discovered categories and folder counts. Opening folders uses
  asynchronous requests, with Newest/A–Z/Year sorting, a local-folder filter,
  and Prev/Next pagination. Newest uses listing timestamps when present and a
  natural-name fallback when no timestamp is available.
- Only the current page's children are inspected, with four requests at once.
  A folder with video and an arbitrarily named picture becomes a poster card
  with Open, Play, Info, My List, Download and Copy link. Other directories
  remain folder tiles; year/bucket folders are not flattened away. Season
  tiles group episode previews/counts under their season name; Open displays
  that season's full paginated file list.
- Games and Software use plain folder/file tiles with Download/Copy link, no
  Play/Info/My List. Non-media downloads are saved as files, never launched.
  Their existing download transport is unchanged; the Step 5 API rewrite has
  **not** been started.
- The common navigation stack preserves the page/filter/sort/pagination and
  folder contents across Back, Search and detail dialogs. Filter typing is
  debounced; Backspace removes a character and Esc leaves the filter field.

## Proof

All worker syntax checks passed. `node --test tests/*.test.mjs`: **15 passed,
0 failed**. Lua parity, search-core, full LuaJIT compilation and direct-URL
encoding checks passed. Editor diagnostics and `git diff --check` passed.

One full-suite run exposed an existing indexer fixture flake: Windows assigned
port 2049, and Node fetch reported `bad port`. The isolated rerun passed. The
fixture now verifies its HTTP transport and retries specifically that error;
the full suite passed after the fixture change. Production indexing code was
not changed.

The fake gateway tests cover a portal and four HTTP servers; symbols
`★ ♥ ♦`, double spaces, arbitrary poster names, TV A–L buckets, season/episode
folders, non-video files, three sorts, filtering, cached/offline fallback,
redirect/host restrictions and 5,000 folders. A 12-entry page fetched at most
13 listings, not all 5,000 children.

Run the Windows integration check with the bundled Node executable:

```powershell
& packaging/out/work/RMMFlix/app/node/node.exe tests/browse_player.mjs
```

It starts an isolated fake gateway and the actual worker, then runs mpv with
the packaged config, uosc, thumbfast and the current Lua script. Inputs use
mpv's own input commands, not physical mouse injection. Results:

```text
PASS browse-loaded
PASS movies-category
PASS english-folder
PASS year-folder
PASS detail-back-to-folder
PASS year-sort
PASS folder-filter
PASS back-restored-english
PASS software-category
PASS software-file-list
```

`rmm-selftest all`: **197 PASS, 0 FAIL** at both 1360×800 and 2560×1440.
Five added checks cover category tile clicks, page-entry visibility, card-action
center clicks, browser state restoration and Software's action restrictions. The ignored runtime
log is `packaging/out/rmm-step4.log`.

## Screenshot approval — still pending

The Windows Computer Use helper returned:
`Computer Use native pipe is unavailable: failed to connect native pipe:
The system cannot find the file specified. (os error 2)`.

Consequently no genuine categories-page screenshot was captured. Physical
mouse operation, visual layout/artwork and live gateway browsing are
**NOT VERIFIED**. A screenshot of the running Browse/categories page is
needed for the user's Step 4 approval before Step 5. No release or installer
has been published as part of this step.
