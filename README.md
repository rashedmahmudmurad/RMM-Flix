# RMM Flix

RMM Flix is a Windows 10/11 media player for the single gateway **http://172.16.50.4/**. It indexes movies and series and displays the library using mpv. The development build uses the installed 64-bit [VLC 3.x desktop runtime](https://www.videolan.org/vlc/) for video playback when available in the default Program Files location. VLC is not bundled. Without that runtime, playback stays in mpv.

## Features

- Featured hero, Continue Watching, Trending, recently added movies and TV series, and My List.
- Poster cards with Play, My List, Download, and Copy link actions; live ranked search and folder browsing.
- Direct-file Download dialog and persistent downloads panel (`J`). Downloads use a two-transfer queue, `.part` files, pause/resume, and a default destination of `%USERPROFILE%\Downloads\RMM Flix`. Select a different folder in the dialog if needed.
- Copy link dialog (`C`) for direct percent-encoded file URLs, with a Copy all links option for folders with multiple files. Download is also available with `D`.
- The VideoLAN player keeps the library open underneath. Back, Escape, or closing the playback window returns to your place. On a normal app restart the library also restores its browsing trail, folder page, sort, filter and search. Temporary actions such as copying links are not replayed.
- Use Settings → Video player to switch between VideoLAN and mpv. The mpv player retains its series auto-next, gateway-folder subtitles, uosc controls and thumbfast previews.
- Optional TMDB details/backdrops in Settings, **off by default**. Folder pictures remain the poster source. No TMDB credentials are bundled in standard packages.

## Install

Download `RMM-Flix-Setup-0.1.1.exe` or `RMM-Flix-Portable.zip` from the release. Verify against `SHA256SUMS.txt`. Install, or extract the portable ZIP into a writable folder and run `RMMFlix.exe`. The first-run screen has no gateway field: the address is fixed. Use **Test connection** to check network access.

On first launch, RMM Flix downloads pinned mpv and 7-Zip components **directly from their upstream distributors** and checks SHA-256 before use. mpv is not included in either RMM Flix package. The installer is unsigned, so Windows SmartScreen may warn.

The following screenshots will be added after the desktop UI walkthrough: home, detail popup, Settings, and downloads panel. See [the building guide](docs/BUILDING.md) for source-build instructions.

## Keys

Arrows navigate; Enter plays; Esc closes dialogs; `/` searches; `D` downloads the selected file; `C` copies a direct link; `J` opens Downloads; `F` toggles fullscreen; `Ctrl+G` opens the gateway folders.

## License and credits

RMM Flix is a modified fork of Orbit Player, originally created by Md Boneyamin Saimon (`queenhunter`). The original authorship remains in the About window and [third-party notices](packaging/THIRD_PARTY_NOTICES.md). RMM Flix source is GPL-3.0-or-later; see [LICENSE](LICENSE).

The [licensing audit](docs/LICENSING_AUDIT.md) explains why mpv is fetched from upstream instead of being redistributed in the RMM Flix packages. No prior Orbit Player executables or ZIPs are tracked in this repository.
