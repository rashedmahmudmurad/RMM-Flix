# Build and release instructions

This is the active project guidance for the RMM Flix fork; the original Orbit Player build prompt has been superseded by the completed rebrand.

Read [docs/BUILDING.md](docs/BUILDING.md) for build commands and [docs/LICENSING_AUDIT.md](docs/LICENSING_AUDIT.md) before publishing. Standard builds embed no default gateway or shared TMDB credentials. Never overwrite existing artifacts; use `-ArchiveExisting` to preserve them first.

Public executable redistribution is currently blocked because the complete corresponding source bundle for the pinned mpv binary and its static dependencies has not been obtained. Do not publish the installer or portable package until that is resolved.
