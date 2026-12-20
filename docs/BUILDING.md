# Building the Windows packages

The build produces `packaging\out\RMM-Flix-Setup-<version>.exe`,
`packaging\out\RMM-Flix-Portable.zip` and `packaging\out\SHA256SUMS.txt`.

## Prerequisites (all free)

- Windows 10/11 x64 with Windows PowerShell 5.1 (built in)
- .NET Framework 4.x C# compiler `csc.exe` (built in, under
  `%WINDIR%\Microsoft.NET\Framework64\v4.0.30319`)
- `curl.exe` and `tar.exe` (built into Windows 10/11). 7-Zip is used instead of `tar` if it is on PATH.
- Inno Setup 6.3 or newer (https://jrsoftware.org/isdl.php), only for the installer

No Node.js, Visual Studio or mpv source build is needed: Node.js, uosc and
thumbfast are downloaded from their official releases, pinned by URL and SHA-256
in `packaging\build.ps1`, and cached in `packaging\.cache`. mpv is not bundled;
the launcher offers to download its pinned archive from upstream on first run.

## Build

```powershell
powershell -ExecutionPolicy Bypass -File packaging\build.ps1 -Version 0.1.1 -NoBuiltinTmdb
# portable zip only:
powershell -ExecutionPolicy Bypass -File packaging\build.ps1 -Version 0.1.1 -SkipInstaller -NoBuiltinTmdb
# explicit Inno Setup compiler:
powershell -ExecutionPolicy Bypass -File packaging\build.ps1 -Iscc "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
# test-only package (see Test builds below; never release it):
powershell -ExecutionPolicy Bypass -File packaging\build.ps1 -Version 0.1.1-test.1 -TestBuild -NoBuiltinTmdb
```

The build stages everything in `packaging\out\work`, then scans the staged text
files for private gateway addresses, local paths and the developer's own TMDB
credentials. If anything is found, it fails.

## UI debug logging

For UI diagnostics, start the launcher from PowerShell in the installed or
extracted app directory. The launcher passes these flags to its normal mpv run:

```powershell
.\RMMFlix.exe "--log-file=$env:TEMP\rmm-debug.log" --msg-level=all=v --script-opts=rmm-debug=yes
```

Debug input tracing is off by default. Reproduce the issue and look for
`click`, `key`, and `action` lines in the log. Clicks report mpv's OSD size,
the video output's client size as reported by mpv, draw size, DPI scale,
scroll position, and the region that took the click. `ok` means the handler
returned without a Lua exception, not that an asynchronous action succeeded.

With debug enabled, run `script-message rmm-selftest all 2560 1440` in the
mpv console for the UI fixture checks. Use `handlers`, `clicks`, `keyboard`,
or `navigation` to run one pass, or omit the dimensions to use the current
OSD size. The navigation pass exercises the real page stack with a fixture.
`Tab` enters or cycles control focus; use the arrows to move and `Enter`
to activate. `Shift+Tab` cycles backwards. `Esc`, `Backspace`, `Alt+Left`,
and mouse Back navigate to the previous page; use `Shift+Backspace` to delete
search text or replace it with Ctrl+A.

The log lists a `PASS` or `FAIL` per control and mode. Handler tests call the
same dispatch functions as clicks, click tests send each region's center
through the Lua mouse handler, and keyboard tests activate the same control
through keyboard focus. File playback, downloads, and clipboard writes are
intercepted, so these checks don't verify physical mouse delivery or I/O.

## Test builds

`-TestBuild` makes a test-only package in `packaging\out\testbuild` (staged in
`packaging\out\testbuild\work`), so the release output in `packaging\out` is not touched:

- Data folder `%LOCALAPPDATA%\RMMFlix-Test`. The launcher refuses to start
  (exit code 86) when its data folder, including one given with `--data-dir=`,
  resolves inside a real data folder: `%LOCALAPPDATA%\RMMFlix`, `%LOCALAPPDATA%\OrbitPlayer`,
  or `%LOCALAPPDATA%\SamOnlineMPV`. Rebranding migrates `OrbitPlayer` first, then `SamOnlineMPV`,
  and retains a `.migrated` rollback copy. A test build migrates only its isolated `OrbitPlayer-Test`
  or `SamOnlineMPV-Test` folders; with `DFX_MIGRATE_ONLY=1` it exits right
  after the migration so tests can compare the copy.
- Its own AppId, mutex (`RMMFlix-Test-Running`) and name (the release name
  plus " Test"), so it installs and uninstalls side by side with a release.
- `DFX_TEST_GUARD=1` for every helper: they exit with code 86 when their data or
  cache folder is inside the real data folder.

Release builds clear `DFX_TEST_GUARD` and the indexer's `DFX_INDEX_*` test
settings at launch. `-NoBuiltinTmdb` is suitable for release: it embeds no
shared TMDB secret, so gateway folder art remains available and TMDB metadata
requires each user to provide their own credentials in Settings and enable the optional TMDB switch. The gateway is fixed at `http://172.16.50.4/`; no gateway build setting is needed. Test packages must never be released.

## Built-in TMDB credentials

Do not use the original author's credentials. The RMM Flix package is built
without built-in TMDB credentials. If a maintainer intentionally builds a variant
with their own credentials, keep them out of source control and supply them only
through:

1. the environment variables `DFX_TMDB_READ_TOKEN` / `DFX_TMDB_API_KEY`
   (not used by the standard RMM Flix release workflow);
2. the local, gitignored file `packaging\secrets\tmdb.local.env` with the lines
   `TMDB_READ_ACCESS_TOKEN=...` and `TMDB_API_KEY=...`.

When supplied, the build verifies credentials against TMDB and obfuscates them
inside the launcher; obfuscation is not secrecy, and anyone with the executable
could recover them. Do not ship shared credentials unless you have explicit
authorization and accept that exposure risk.

## Package layout

```
RMMFlix.exe          launcher (setup dialog, data location, process lifetime)
README.txt, THIRD_PARTY_NOTICES.txt, licenses\
app\node\                  node.exe
app\rmm-flix\              player Lua script, helper workers (*.mjs), img2bgra.exe
app\config\                mpv config dir: mpv.conf, input.conf, uosc, thumbfast
portable.flag              portable zip only
```

At first run, the user may approve direct downloads of the pinned mpv archive
from shinchiro's upstream release and `7zr.exe` from 7-Zip. Both SHA-256 values are
checked before extraction into the user's RMM Flix data folder. The installer
and ZIP do not contain either binary.

## Updating a pinned component

Change its URL, file name and SHA-256 in `$Pins` in `packaging\build.ps1`,
update `packaging\THIRD_PARTY_NOTICES.md` and the matching text in
`packaging\licenses`, then rebuild and retest.

The current mpv pin is the x86_64 Windows archive from shinchiro's build page,
listed by <https://mpv.io/installation/>:
`https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/mpv-x86_64-20261210-git-afd386480c.7z`.
Its expected SHA-256 is
`f91b579ecbbf620c7dcd4de100e5a79589fb5ea224e9d2e95c78c792d5eea63a`.
The launcher verifies this hash before using the upstream download. The upstream
release does not bundle all corresponding source for statically linked
dependencies; do not include that binary in RMM Flix release assets until its
matching source bundle is available. See `packaging/THIRD_PARTY_NOTICES.md`.

## GitHub Actions

`.github/workflows/build-windows.yml` builds both packages on `windows-latest`
when started manually (*Actions > Build Windows packages > Run workflow*) or on
pull requests that touch the player or packaging. It uploads them as workflow
artifacts only when the binary-redistribution audit permits it; it never creates a release.

## Release checklist (manual, needs approval)

Before the checklist, run the TMDB request-policy tests (local fake TMDB only, see
`docs/TMDB_REQUEST_POLICY.md`): worker policy and limits, zero TMDB requests during
indexing, index refresh and homepage building on a 300,000-entry synthetic gateway,
the player's request context in the real GUI, and the worker exiting when its player
closes or crashes. Each test counts requests on both the fake server and the worker.

1. A GPL-compatible project licence is in `LICENSE`.
2. Packages are tested on a clean Windows 11 machine (install, first-run
   setup, playback, upgrade from the previous version, uninstall with Keep and
   with Delete; portable extract/run/delete). Never release a `-TestBuild` or
   `-NoBuiltinTmdb` package.
3. Confirm the public packages do not contain mpv. If they do, obtain and include the complete corresponding source archive for the exact mpv binary and every static dependency before redistribution.
4. `SHA256SUMS.txt` is published with the packages.
5. Confirm a fresh install has no private gateway or shared TMDB credentials and documents that TMDB is opt-in with user-supplied keys.
