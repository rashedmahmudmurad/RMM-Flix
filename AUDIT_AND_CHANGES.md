# RMM Flix project status

## Rebrand and packaging

- Product identity, launcher, installer, package output names, source folder, README, and Windows workflow use RMM Flix.
- Existing user data remains migratable from the former Orbit Player and SamOnline MPV data directories.
- Standard package builds embed neither TMDB credentials nor a default gateway. Users configure their own gateway and optional authorized TMDB credentials.
- Pinned third-party downloads are SHA-256 verified by `packaging/build.ps1`.
- The Windows workflow uploads build artifacts only; it does not create or publish a GitHub Release.

## Verification and remaining release conditions

Node, Lua parity, and search-core checks have passed during local work. Windows package generation and the current test/build results are recorded in the task completion report.

The pinned mpv release does not provide the complete corresponding source for every statically linked dependency. **Public redistribution of the executable is on hold** until the complete matching source bundle is obtained and included. The public source links alone do not satisfy that requirement; details are in [docs/LICENSING_AUDIT.md](docs/LICENSING_AUDIT.md).

This workspace is not a Git checkout and has no configured remote. The GitHub repository URL for this fork has not been provided, so no upload or release has been attempted.

The original Orbit Player authorship and attribution are retained in About and the project documentation. Legacy Orbit Player/SamOnline references in migration and compatibility code are intentional.
