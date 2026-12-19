# RMM Flix project status

## Rebrand and packaging

- Product identity, launcher, installer, package output names, source folder, README, and Windows workflow use RMM Flix.
- Existing user data remains migratable from the former Orbit Player and SamOnline MPV data directories.
- Standard package builds embed no TMDB credentials. The only gateway is `http://172.16.50.4/`, with no editable address. Optional TMDB is off by default and requires user credentials.
- Pinned third-party downloads are SHA-256 verified by `packaging/build.ps1`.
- The Windows workflow uploads build artifacts only; it does not create or publish a GitHub Release.

## Verification and remaining release conditions

Node, Lua parity, and search-core checks have passed during local work. Windows package generation and the current test/build results are recorded in the task completion report.

The RMM Flix installer and portable ZIP **do not bundle mpv**. On first run, the launcher fetches a pinned archive directly from the upstream distributor and checks its SHA-256. Do not repack that mpv binary into the RMM Flix release without resolving the corresponding-source requirement; details are in [docs/LICENSING_AUDIT.md](docs/LICENSING_AUDIT.md).

This workspace is a Git checkout on the local `release/0.2.0` branch, with the `origin` remote pointing at `https://github.com/rashedmahmudmurad/RMM-Flix.git`. No v0.2.0 push, tag, or release has been attempted; the owner requested approval before those steps.

The original Orbit Player authorship and attribution are retained in About and the project documentation. Legacy Orbit Player/SamOnline references in migration and compatibility code are intentional.
