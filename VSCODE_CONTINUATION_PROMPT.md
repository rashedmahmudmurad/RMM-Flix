# RMM Flix continuation notes

The RMM Flix rebrand has been selected and applied. The active project is in `rmm-flix/`; the launcher is `packaging/launcher/RMMFlixLauncher.cs`; the Windows package workflow is `.github/workflows/build-windows.yml`.

Standard packages should be built without shared TMDB credentials or a maintainer gateway:

```powershell
powershell -ExecutionPolicy Bypass -File packaging\build.ps1 -Version 0.1.0 -NoBuiltinTmdb -NoDefaultGateway
```

Run the Node, Lua parity, and search-core checks after code changes. Preserve old artifacts and use the build script's `-ArchiveExisting` option when output names collide.

Before publishing any executable publicly, resolve the mpv corresponding-source blocker in [docs/LICENSING_AUDIT.md](docs/LICENSING_AUDIT.md). The source bundle for the pinned mpv and all statically linked dependencies is not currently available. Do not create a public release until it is included.

The RMM Flix repository URL is https://github.com/rashedmahmudmurad/RMM-Flix. Original Orbit Player attribution is retained in the About window, while its source repository link points to the RMM Flix fork.
