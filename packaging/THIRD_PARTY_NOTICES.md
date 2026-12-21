# RMM Flix - Third-party notices

RMM Flix bundles the third-party components described below, except mpv. Their
licence texts are in the `licenses` folder next to this file.

## mpv (media player engine)

- Files: **not bundled** in the installer or portable ZIP. On first run, with the user's consent, RMM Flix downloads the pinned archive directly from the upstream distributor into the user's local data folder, verifies its SHA-256, and extracts it there using `7zr.exe` downloaded directly from [7-Zip](https://www.7-zip.org/download.html) and verified against SHA-256 `256feca8e274e5da655e2a284fabafd9f554365eb164862089dacd4e8276d282`. Neither binary is redistributed by RMM Flix.
- Version: shinchiro x86_64 Windows build released 2026-12-10, mpv commit
  `afd386480c27e8556e9fdef503a9ca82ab754d4f`, FFmpeg commit
  `a08586ab61540afbf523538f6896af8969a22483`. FFmpeg and other libraries are
  statically linked. This is an unmodified third-party binary from the build
  listed on mpv's official Windows installation page; RMM Flix did not build
  or patch it.
- Licence: mpv is GPL-2.0-or-later (`licenses\mpv-Copyright.txt`,
  `licenses\mpv-LICENSE.GPL.txt`, `licenses\mpv-LICENSE.LGPL.txt`). FFmpeg in
  this build is configured with `--enable-gpl --enable-version3` and without
  `--enable-nonfree` (recipe `packages/ffmpeg.cmake`), so
  the upstream `mpv.exe` is licensed under the GNU GPL version 3 or later
  (`licenses\GPL-3.0.txt`).
- Binary source: https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/mpv-x86_64-20261210-git-afd386480c.7z
  (SHA-256 `f91b579ecbbf620c7dcd4de100e5a79589fb5ea224e9d2e95c78c792d5eea63a`),
  downloaded after confirming shinchiro is listed at https://mpv.io/installation/.
- Corresponding source references: mpv
  https://github.com/mpv-player/mpv/tree/afd386480c27e8556e9fdef503a9ca82ab754d4f;
  FFmpeg https://github.com/FFmpeg/FFmpeg/tree/a08586ab61540afbf523538f6896af8969a22483;
  build recipe https://github.com/shinchiro/mpv-winbuild-cmake/tree/75033c1e5b207aee88d0c44a5839331ba64dfb5d.
  The upstream release provides the binary, not a complete corresponding-source
  bundle for all statically linked dependencies. RMM Flix therefore does not
  redistribute that binary. These links document provenance, not a complete
  corresponding-source bundle. Do not add mpv to a RMM Flix release without
  first resolving its corresponding-source requirements.
- No `d3dcompiler` DLL is redistributed; Windows 10/11 already include `d3dcompiler_47.dll`.

## uosc (on-screen controls)

- Files: `app\config\scripts\uosc\`, `app\config\fonts\`
- Version 5.12.0, https://github.com/tomasklaen/uosc
- Licence: LGPL-2.1 (`licenses\uosc-LICENSE.LGPL.txt`)
- Modified by RMM Flix on 2026-12-20: the runtime options callback also invokes
  `update_display_dimensions()` so height/DPI scale changes take effect immediately.
  The complete change is in [patch-uosc.ps1](patch-uosc.ps1); the installed Lua
  source includes the change and its dated comment. User-facing options are set
  by the RMM Flix playback script and `app\config\script-opts\uosc.conf`
  (`autohide=yes`, `controls=`). The macOS and Linux helper binaries are omitted.
- `app\config\scripts\uosc\bin\ziggy-windows.exe` is uosc's own helper (Go). Its
  Go dependencies compiled into the binary (from its embedded module list, go1.23.1) are:
  - github.com/atotto/clipboard v0.1.4, BSD-3-Clause
    (`licenses\ziggy-dep-atotto-clipboard-BSD-3-Clause.txt`)
  - github.com/pkg/browser v0.0.0-20240102092130-5ac0b6a4141c, BSD-2-Clause
    (`licenses\ziggy-dep-pkg-browser-BSD-2-Clause.txt`)
  - golang.org/x/sys v0.28.0, BSD-3-Clause
    (`licenses\ziggy-dep-golang-x-sys-BSD-3-Clause.txt`)
- `app\config\fonts\uosc_icons.otf` is Google's Material Icons Round font
  ("Copyright 2019 Google LLC"), licensed Apache-2.0
  (`licenses\uosc-icons-Material-Icons-Apache-2.0.txt`).

## thumbfast (seek-bar thumbnails)

- File: `app\config\scripts\thumbfast.lua`
- Commit 330d25ff55c749046051370a2afe5cd045e8f9fe, https://github.com/po5/thumbfast
- Licence: MPL-2.0 (`licenses\thumbfast-LICENSE.MPL-2.0.txt`). Unmodified; the
  source is the file itself.

## Node.js (runtime for the catalog helper workers)

- Files: `app\node\node.exe`, `app\node\LICENSE`
- Version 26.15.0, https://nodejs.org/
- Licence: MIT, plus the licences of its bundled dependencies (`licenses\node-LICENSE.txt`).

## Inno Setup (installer only)

The installer (`RMM-Flix-Setup-<version>.exe`) is created with Inno Setup
(https://jrsoftware.org/isinfo.php); see `licenses\innosetup-license.txt`.

## TMDB

This product uses the TMDB API but is not endorsed or certified by TMDB.
Movie metadata, posters and ratings can be fetched from TMDB using credentials
the user supplies in Settings. This build includes no shared TMDB credentials.
https://www.themoviedb.org/

The About window shows TMDB's official logo (`blue_short`, downloaded unmodified
from TMDB's logo assets; the original SVG is kept in `shared/about/` of the
source tree, and the launcher embeds a PNG render of it). The TMDB name and logo
are TMDB's trademarks and are used only for the required attribution.

## Octicons (GitHub mark in the About window)

- Icon: `mark-github` from https://github.com/primer/octicons, rendered in white
  and embedded in the launcher (`RMMFlix.exe`) as a link icon to the project repository.
- Licence: MIT (`licenses\octicons-LICENSE.MIT.txt`). The GitHub name and logo
  are trademarks of GitHub, Inc.

## Windows components used but not redistributed

`curl.exe`, `tar.exe` and the .NET Framework 4.8 are part of Windows 10/11 and
are used from the system.
