# RMM Flix 0.1.1

This release includes the RMM Flix Windows installer and portable ZIP, with per-video Download and Copy link actions.

The packages do **not** contain mpv or 7-Zip binaries. On first launch, after you configure a gateway, the app offers to download the pinned mpv archive and 7-Zip extractor directly from their upstream distributors. Both downloads are verified by SHA-256 before extraction. An internet connection is required for this first-run setup.

No media gateway address or TMDB credential is bundled. Enter your own gateway URL in Settings; TMDB metadata is optional and requires your own credentials.

Download `RMMFlix-Setup.exe` to install, or extract `RMMFlix-Portable.zip` to a writable folder. Check the downloads against `SHA256SUMS.txt`. Windows may show a SmartScreen warning because the installer is not code-signed.

Source code, build instructions, license and third-party notices are included in the repository. Do not repackage the upstream mpv download with RMM Flix without satisfying its matching-source obligations.
