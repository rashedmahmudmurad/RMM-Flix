# RMM Flix

RMM Flix is a Windows 10/11 media player for the single gateway **http://172.16.50.4/**. It indexes movies and series and displays the library using mpv. Videos open in an already-installed external VLC or PotPlayer when selected; mpv remains available as the built-in fallback. RMM Flix does not bundle either external player.

## Features

- Featured hero, Continue Watching, Trending, recently added movies and TV series, and My List.
- Poster cards with Play, My List, Download, and Copy link actions; live ranked search and folder browsing.
- Direct-file Download dialog and persistent downloads panel (`J`). Downloads use a two-transfer queue, `.part` files, pause/resume, and a default destination of `%USERPROFILE%\Downloads\RMM Flix`. Select a different folder in the dialog if needed.
- Copy link dialog (`C`) for direct percent-encoded file URLs, with a Copy all links option for folders with multiple files. Download is also available with `D`.
- The library stays open underneath external players. Closing a player returns to your place. On an app restart the library restores its browsing trail, folder page, sort, filter and search.
- Settings lets you choose external VLC, external PotPlayer, automatic external-player detection, or mpv.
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
