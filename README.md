# RMM Flix

RMM Flix is a Windows media player for h5ai-style HTTP media gateways. It indexes folders for browsing and search, then plays media using mpv downloaded directly from its upstream distributor on first run.

<!-- Screenshot: replace with a current RMM Flix screenshot before publishing. -->

## Features

- Poster-based library, gateway folder browser, filters, search, bookmarks, and Continue Watching.
- Native playback through mpv, with subtitles, audio-track selection, and seeking controls.
- Per-video **Download** and **Copy link** actions from the details panel.
- Optional TMDB metadata. **No TMDB credentials are bundled**; add your own authorized TMDB key/token in Settings if desired.
- Windows installer and portable ZIP build targets.

## Download and setup

The current local build outputs are `packaging/out/RMMFlix-Setup.exe` and `packaging/out/RMMFlix-Portable.zip` (when generated). Verify downloads with `packaging/out/SHA256SUMS.txt`.

Install with the setup executable, or extract the portable ZIP to a writable folder and run `RMMFlix.exe`. On first launch, enter your own media gateway URL in Settings and use **Test connection**. When prompted, allow RMM Flix to fetch the pinned mpv archive and 7-Zip extractor directly from their upstream distributors; the app checks their SHA-256 values before using them. The gateway is not configured by default. Windows may show SmartScreen for unsigned builds.

## Build from source

See [docs/BUILDING.md](docs/BUILDING.md). The reproducible packaging script pins third-party downloads and verifies their SHA-256. It outputs the installer, portable ZIP, and checksums under `packaging/out/`.

## Privacy and credentials

Do not commit gateway addresses, TMDB credentials, `*.env` files, or user data. TMDB keys are optional and belong to the user who supplies them. The release workflow does not embed shared TMDB credentials or a private gateway.

## Credits and license

RMM Flix is a modified fork of the Orbit Player project, originally created by Md Boneyamin Saimon (`queenhunter`). Original author attribution is retained in the About window; the repository link points to this RMM Flix fork.

The project is licensed under GPL-3.0-or-later; see [LICENSE](LICENSE). Third-party components retain their own licenses; see [packaging/THIRD_PARTY_NOTICES.md](packaging/THIRD_PARTY_NOTICES.md) and [docs/LICENSING_AUDIT.md](docs/LICENSING_AUDIT.md).

**Distribution note:** mpv is not included in the RMM Flix downloads. The pinned upstream Windows mpv archive does not include the complete corresponding source for all statically linked dependencies, so do not redistribute that archive or its extracted binaries as part of RMM Flix without resolving the source requirement. The RMM Flix source repository is [rashedmahmudmurad/RMM-Flix](https://github.com/rashedmahmudmurad/RMM-Flix).
