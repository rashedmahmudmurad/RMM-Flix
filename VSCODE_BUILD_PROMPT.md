# Build and release instructions

This is the active project guidance for the RMM Flix fork; the original Orbit Player build prompt has been superseded by the completed rebrand.

Read [docs/BUILDING.md](docs/BUILDING.md) for build commands and [docs/LICENSING_AUDIT.md](docs/LICENSING_AUDIT.md) before publishing. Standard builds embed no default gateway or shared TMDB credentials. Never overwrite existing artifacts; use `-ArchiveExisting` to preserve them first.

The public installer and portable ZIP exclude mpv. The launcher offers a direct, hash-verified download from upstream on first run. Do not add mpv to RMM Flix release assets until the matching corresponding source bundle is obtained.
