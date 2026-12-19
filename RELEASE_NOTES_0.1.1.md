# RMM Flix 0.1.1

RMM Flix is a Windows 10/11 media player for the single gateway `http://172.16.50.4/`. This release adds a dark featured homepage, Continue Watching, Trending, recent movies and TV series, My List, direct-file Download and Copy link dialogs, a persistent downloads queue, and gateway-folder subtitle loading. TMDB details are optional and off by default.

## Install

- `RMM-Flix-Setup-0.1.1.exe`: Windows installer.
- `RMM-Flix-Portable.zip`: extract to a writable folder and run `RMMFlix.exe`.
- `SHA256SUMS.txt`: SHA-256 checksums for both downloads.

The installer is **unsigned**; Windows SmartScreen may warn. The packages **do not include mpv**. On first run, RMM Flix downloads the pinned mpv archive directly from its upstream distributor and verifies its SHA-256 before use. The same applies to the 7-Zip extractor.

## Network and controls

The player works only on a network that can reach `172.16.50.4` and the associated `172.16.50.x` media servers. There is no gateway address field. `D` opens Download for the selected file; `C` opens Copy link; `J` shows the downloads panel. Downloads default to `%USERPROFILE%\Downloads\RMM Flix` and can be paused, resumed or cancelled.

## Source and credits

RMM Flix is GPL-3.0-or-later and is a modified fork of Orbit Player by Md Boneyamin Saimon (`queenhunter`). See `LICENSE`, `packaging/THIRD_PARTY_NOTICES.md`, and `docs/LICENSING_AUDIT.md` in the source repository. mpv is deliberately not redistributed as part of these release assets.

## Verification status

Local automated tests and package builds passed before this release candidate. A full desktop screenshot/playback walkthrough and the GitHub Actions run must still be completed before publication; do not describe those checks as passed until they actually pass.
