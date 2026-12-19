# RMM Flix licensing and redistribution status

This is a project compliance tracking note, not legal advice. Last updated 2026-12-20.

## Components in the package

| Component | Source / version | License and notices |
|---|---|---|
| RMM Flix launcher, Lua UI, and helper workers | This repository; modified from the Orbit Player project | GPL-3.0-or-later; see `LICENSE` and `packaging/licenses/GPL-3.0.txt`. Original author attribution is retained. |
| mpv / FFmpeg engine | Not bundled. On first run, users may download the pinned shinchiro x86_64 Windows release dated 2026-12-10 directly from upstream; mpv commit `afd386480c27e8556e9fdef503a9ca82ab754d4f`; FFmpeg commit `a08586ab61540afbf523538f6896af8969a22483`. | GPL family as described in `packaging/THIRD_PARTY_NOTICES.md`; notices and license texts ship in the package. |
| Node.js | 26.15.0 Windows x64 | MIT and bundled dependency notices. |
| uosc | 5.12.0 | LGPL-2.1; its dependency notices are included. |
| thumbfast | pinned commit `330d25ff55c749046051370a2afe5cd045e8f9fe` | MPL-2.0. |
| Inno Setup | Build-time installer compiler | Inno Setup license; the compiler itself is not bundled as a separate component. |

Exact download URLs, hashes, source references, and shipped notice paths are in [packaging/THIRD_PARTY_NOTICES.md](../packaging/THIRD_PARTY_NOTICES.md).

## Outstanding corresponding-source requirement

The pinned mpv artifact is a prebuilt binary from [shinchiro/mpv-winbuild-cmake](https://github.com/shinchiro/mpv-winbuild-cmake). Its release supplies the executable archive, but the project has not obtained a complete corresponding-source archive covering the exact mpv, FFmpeg, statically linked dependencies, and build scripts for this binary. RMM Flix's public installer and portable ZIP therefore **exclude mpv entirely**. On first run, the user can choose to download that archive directly from upstream; the launcher verifies the pinned SHA-256 before use.

The upstream source repository links and the available commit references are not a substitute for the complete matching source bundle. **Do not add the mpv binary to RMM Flix's packages or GitHub release until the matching source bundle is obtained and included.** The mpv-free RMM Flix launcher and installer can be published separately.

## Build and metadata safeguards

- Standard builds use `-NoBuiltinTmdb`; no shared TMDB key is embedded. The product's sole gateway is `http://172.16.50.4/`.
- Preserve the notices and license files from `packaging/licenses/` when packaging or redistributing, together with `packaging/THIRD_PARTY_NOTICES.md`.
- Keep the original Orbit Player author attribution and identify RMM Flix as a modified fork.
- Before a public release, verify that the package excludes mpv and publish the package checksums. Bundling mpv in a future release requires the exact corresponding source bundle.
