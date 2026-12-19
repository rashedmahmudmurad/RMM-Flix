# RMM Flix licensing and redistribution status

This is a project compliance tracking note, not legal advice. Last updated 2026-12-20.

## Components in the package

| Component | Source / version | License and notices |
|---|---|---|
| RMM Flix launcher, Lua UI, and helper workers | This repository; modified from the Orbit Player project | GPL-3.0-or-later; see `LICENSE` and `packaging/licenses/GPL-3.0.txt`. Original author attribution is retained. |
| mpv / FFmpeg engine | shinchiro x86_64 Windows release dated 2026-12-10; mpv commit `afd386480c27e8556e9fdef503a9ca82ab754d4f`; FFmpeg commit `a08586ab61540afbf523538f6896af8969a22483` | GPL family as described in `packaging/THIRD_PARTY_NOTICES.md`; notices and license texts ship in the package. |
| Node.js | 26.15.0 Windows x64 | MIT and bundled dependency notices. |
| uosc | 5.12.0 | LGPL-2.1; its dependency notices are included. |
| thumbfast | pinned commit `330d25ff55c749046051370a2afe5cd045e8f9fe` | MPL-2.0. |
| Inno Setup | Build-time installer compiler | Inno Setup license; the compiler itself is not bundled as a separate component. |

Exact download URLs, hashes, source references, and shipped notice paths are in [packaging/THIRD_PARTY_NOTICES.md](../packaging/THIRD_PARTY_NOTICES.md).

## Outstanding corresponding-source requirement

The pinned mpv artifact is a prebuilt binary from [shinchiro/mpv-winbuild-cmake](https://github.com/shinchiro/mpv-winbuild-cmake). Its release supplies the executable archive, but the project has not obtained a complete corresponding-source archive covering the exact mpv, FFmpeg, statically linked dependencies, and build scripts for this binary.

The upstream source repository links and the available commit references are not a substitute for the complete matching source bundle. **Do not publicly redistribute RMM Flix packages containing this mpv binary until that bundle is obtained and included.** The app source and a local executable can still be built for development and personal use; this finding specifically blocks public binary redistribution.

## Build and metadata safeguards

- Standard builds use `-NoBuiltinTmdb -NoDefaultGateway`; no shared TMDB key or private gateway is embedded.
- Preserve the notices and license files from `packaging/licenses/` when packaging or redistributing, together with `packaging/THIRD_PARTY_NOTICES.md`.
- Keep the original Orbit Player author attribution and identify RMM Flix as a modified fork.
- Before a public release, attach the exact corresponding source bundle and publish the package checksums.
