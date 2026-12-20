# RMM Flix - Installation and usage

RMM Flix is a desktop media player for h5ai media
gateways. It has a poster homepage, a folder browser and global
search, and plays everything natively in mpv.

Requirements: Windows 10 (1809) or Windows 11, 64-bit, and network access to
your gateway. Nothing else is needed: mpv, uosc, thumbfast and Node.js are bundled.

## Install (RMM-Flix-Setup-<version>.exe)

1. Run `RMM-Flix-Setup-0.1.1.exe` for version 0.1.1. By default it installs for the current user
   only (no administrator prompt); choose "Install for all users" if you prefer.
2. Leave "Create a desktop shortcut" ticked if you want one.
3. Start Menu entries: **RMM Flix**, **RMM Flix Settings**,
   **RMM Flix Read Me** and **Uninstall RMM Flix**.

Uninstall from *Settings > Apps* or the Start Menu. You are then asked what to do
with your settings, bookmarks, history, search index and caches:

- **Keep my data (recommended)** is the default (Enter). Everything stays in
  `%LOCALAPPDATA%\RMMFlix`, and a later installation continues where you left off.
- **Delete my data** asks once more, with **No** as the default, before the folder
  is removed. This cannot be undone.

A silent uninstall (`unins000.exe /VERYSILENT`) always keeps your data.

## Portable (RMMFlix-Portable.zip)

1. Extract the zip to a writable folder, for example a USB drive or
   `D:\Apps`. Do not extract it into `Program Files`.
2. Run `RMMFlix.exe` in the extracted `RMMFlix-Portable` folder.

The file `portable.flag` switches on portable mode: all user data is written to
the `data` folder next to the exe, separate from the bundled files in `app`.
To upgrade, replace everything except `data`. To remove it, delete the folder.

## First launch

The Settings window appears the first time the player starts:

- **Gateway URL** (required): the address of your gateway, for example
  `http://192.168.0.10/`. Nothing is preconfigured.

TMDB posters, ratings, backdrops and details are optional. This build has no
shared TMDB credentials. If you have authorized credentials, enter them under
**Advanced: TMDB credentials** in Settings; the fields are masked, and an empty
field keeps the current value. Gateway browsing and playback work without TMDB.

TMDB is only asked about titles on the homepage, your searches and titles you
open; browsing folders and watching videos never contact TMDB. If TMDB is
unavailable or limits requests, the player pauses TMDB requests for a while and
keeps showing the posters and details it already has.

Use **Test connection** to check the gateway and TMDB, then **Save and launch**. To change them
later, open **RMM Flix Settings** from the Start Menu, or run
`RMMFlix.exe --setup` (portable).

The first start builds a search index of your gateway in the background; the
homepage and search fill in as it progresses.

### Video actions

Open a video’s details panel by clicking its card or pressing `i`. For direct
video files, the panel includes:

- **Download** — opens a file chooser with sizes, checkboxes for video/subtitle
  files, and the destination. The default is `Downloads\RMM Flix`; **Change
  folder** opens the Windows folder picker. Press **Download** to queue the
  checked files.
- **Copy link** — immediately copies a direct file's percent-encoded URL and
  shows **✓ Copied!** with the full URL. The popup closes after two seconds;
  **Esc** closes it sooner. Long links have **URL < / URL >** preview pages.
  For a folder with multiple files, choose a file or use **Copy all links**
  (one URL per line).

Open a folder's Download action to choose its files. For a series, open the
desired season first. Games and Software offer file download/copy actions
without running their contents.

Use the **Downloads** top-bar item or **J** to see progress, speed and ETA,
pause/resume/cancel transfers, open a completed file's folder, or play completed
media. Up to two files transfer at once. Downloads continue during playback;
unfinished transfers are retained when you close/reopen RMM Flix. Servers that
do not support resume restart the file safely instead of appending duplicates.

## Where your data is stored

| | Installed | Portable |
|---|---|---|
| Settings (`config.json`) | `%LOCALAPPDATA%\RMMFlix` | `data\` |
| Bookmarks, history | `%LOCALAPPDATA%\RMMFlix` | `data\` |
| Poster and metadata cache | `%LOCALAPPDATA%\RMMFlix\tmdb_cache` | `data\tmdb_cache` |
| Search index (one per gateway) | `%LOCALAPPDATA%\RMMFlix\cache\indexes\<gateway>` | `data\cache\indexes\<gateway>` |
| Homepage (one per gateway) | `%LOCALAPPDATA%\RMMFlix\home\<gateway>` | `data\home\<gateway>` |
| Logs | `%LOCALAPPDATA%\RMMFlix\logs` | `data\logs` |

**Upgrading from earlier names.** Earlier versions used `%LOCALAPPDATA%\OrbitPlayer` or
`%LOCALAPPDATA%\SamOnlineMPV`. RMM Flix checks those folders and migrates the first available folder to
`%LOCALAPPDATA%\RMMFlix`, verifies every file (file list, size and SHA-256) and then renames the old folder
to `SamOnlineMPV.migrated`, which stays as a rollback copy. If anything goes wrong, nothing is changed: RMM Flix
uses the old folder for that session and tries again at the next start. If both folders already exist, nothing is
merged and `RMMFlix` is used. The portable version keeps its `data` folder as it is. To go back to the
old data, close RMM Flix, delete `%LOCALAPPDATA%\RMMFlix` and rename `SamOnlineMPV.migrated` back to
`SamOnlineMPV`. When you no longer need the rollback copy, delete `SamOnlineMPV.migrated`, or choose
*Delete my data* when uninstalling.

`<gateway>` is derived from the gateway address, for example `http://192.168.1.10/`
becomes `192.168.1.10`. Each gateway keeps its own search index and homepage, so
switching gateways in Settings and back reuses them. The index is refreshed in the
background every 6 hours (new and changed files are merged in) and the refresh
pauses while a video plays.

**Upgrading from 0.1.0:** the first start moves the existing search index
(`cache\search_index.tsv`) and homepage into the per-gateway folders, after
verifying the copies; nothing is rebuilt. Going back to 0.1.0 afterwards is not
supported: 0.1.0 only looks for `cache\search_index.tsv`, which no longer exists,
so it builds its search index again from scratch.

`config.json` holds your gateway address and, only if you entered them in
Settings, your own TMDB credentials in plain text. In installed mode it is readable only by your Windows
account. Do not share it or the portable `data` folder. Settings and your own
credentials are kept across restarts and upgrades.

The player uses its own mpv configuration (`app\config`). An existing mpv
installation and its `%APPDATA%\mpv` settings are never loaded or changed.

## Keys

The homepage is a poster library: a sidebar with Home, Movies, TV Series and Anime, filters for quality
(4K, 1080p, 720p), audio (Dual Audio, Bengali, English) and type (Movies, Series), and a poster grid. Filters
combine: options inside one group widen the list, different groups narrow it. The **Gateway** entry at the foot
of the sidebar opens the original server folders in the same style (same sidebar, posters and grid) with a
breadcrumb and a Back arrow; the server's own artwork is shown where a folder has one. Search uses the same
layout. Ctrl+O switches to the previous row-style homepage and back.

Library (homepage, folders, search):

| Key | Action |
|---|---|
| Arrow keys / mouse | Move the selection |
| Enter | Open a folder, title or file |
| Click | Homepage: show the details panel, click the same card again to open it. Folders, search and bookmarks: open the item. List view (Ctrl+G): double-click a row |
| `i` | Show or hide the details panel |
| `q` | Switch quality (for example 1080p / 720p) |
| Backspace | Back |
| `/` | Search |
| Tab | Switch focus between the sidebar and the posters |
| Ctrl+H | Homepage (from anywhere in the library, the gateway folders, search or bookmarks) |
| Ctrl+G | On the homepage: open the gateway folders. In the folders: poster grid / list |
| Ctrl+S | Sort the library: Recent, A-Z, Year |
| Ctrl+O | Library homepage / classic row homepage |
| Ctrl+B | Bookmark the selected item |
| Ctrl+M | Show bookmarks |
| Ctrl+R | Refresh posters (each title at most once per 10 minutes; not while TMDB is paused) |
| F2 | Show all releases |

The details panel (`i`) shows metadata and actions, including Play, Bookmark, Download, and Copy link. Continue Watching resumes unfinished titles; Bookmarks (`Ctrl+M`) lists saved titles.

Playback:

| Key | Action |
|---|---|
| Space | Play / pause |
| Left / Right | Seek 5 s |
| Shift+Left / Shift+Right | Seek 30 s |
| Up / Down | Volume |
| Enter or F | Toggle fullscreen |
| Esc | Leave fullscreen; when not in fullscreen, return to the library |
| M | Mute |
| Backspace | Stop and return to the library |
| `g` | Show / hide the library overlay |

Subtitles, audio tracks, speed and quality are in the uosc control bar at the
bottom of the video.

## Troubleshooting

- **"No gateway configured"**: open Settings and enter the gateway URL.
- **Gateway not reachable**: the gateway is usually only reachable on its own
  network (ISP or LAN). Check the address in a browser.
- **No posters or ratings**: TMDB may be unreachable from your network, or
  credentials you entered under Advanced were rejected; verify them with your
  TMDB account and use Test connection again. No built-in credentials are supplied.
- **New titles show no poster for a while**: after repeated TMDB errors the
  player pauses TMDB requests (1 minute at first, longer if errors continue).
  Posters already loaded stay visible, and Ctrl+R waits until the pause ends.
  Titles first seen while browsing folders get their poster once they appear on
  the homepage or in a search.
- **"Already running"**: only one instance can run at a time.
- Logs for support are in the `logs` folder listed above.

## Licences

mpv is GPL; uosc LGPL-2.1; thumbfast MPL-2.0; Node.js MIT. See
`THIRD_PARTY_NOTICES.txt` and the `licenses` folder.
