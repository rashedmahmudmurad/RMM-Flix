# Changelog

## 0.2.0 — 2026-12-20

- Locked the Windows player to `http://172.16.50.4/` and migrated legacy saved gateway settings.
- Added a dark featured-home layout with horizontal rows, My List, card actions, and a full-screen offline retry state.
- Added a persistent two-transfer download worker, confirmation dialog, downloads panel, direct-link chooser, and safe clipboard bridge.
- Made TMDB optional and off by default, while retaining gateway-folder poster artwork.
- Added gateway-folder subtitle loading and reduced the next-episode prompt to five seconds.
- Pinned GitHub Actions by commit SHA and kept release packages free of bundled mpv.

## 0.1.0 — 2026-12-20

- Rebranded the Windows player as RMM Flix.
- Added migration support for prior Orbit Player and SamOnline MPV user-data folders.
- Updated packaging names, documentation, and Windows CI artifact paths.
- Removed shared TMDB credentials and private gateway defaults from the release build workflow.
- Pinned and SHA-256-verified Windows dependencies.
- Public binary redistribution remains pending the complete corresponding source bundle for the bundled mpv build and its static dependencies.
