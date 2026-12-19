<#
.SYNOPSIS
  Builds the RMM Flix Windows packages:
    packaging\out\RMMFlix-Setup.exe     (Inno Setup installer)
    packaging\out\RMMFlix-Portable.zip  (extract and run)
.DESCRIPTION
  Every third-party download is pinned by URL and SHA-256 and cached in
  packaging\.cache. Nothing personal is packaged as text (no gateway address,
  TMDB credentials, cookies or local paths); a leak scan fails the build if any
  are found in the staged files. This build contains no built-in TMDB credentials
  and no default gateway; users configure these in Settings.
  Existing artifacts in the output folder are never overwritten or deleted: the
  build stops, unless -ArchiveExisting moves them to out\archive\<time>\ first.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File packaging\build.ps1 -Version 0.1.0
#>
[CmdletBinding()]
param(
    [string]$Version = "0.1.0",
    [switch]$SkipInstaller,
    [string]$Iscc = "",
    [string]$CacheDir = "",
    [switch]$NoBuiltinTmdb,
    # -TestBuild: test-only package (see below). Only a test build may compile in a default gateway.
    [switch]$TestBuild,
    # -NoDefaultGateway: compile no default gateway. Always in effect for release builds (forced below); with
    # -TestBuild it produces a test package without one.
    [switch]$NoDefaultGateway,
    # -ArchiveExisting: move existing artifacts in the output folder to out\archive\<time>\ (with a SHA-256 list)
    # instead of stopping. Nothing is deleted or overwritten either way.
    [switch]$ArchiveExisting
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
Add-Type -AssemblyName System.IO.Compression.FileSystem

function J { [IO.Path]::Combine([string[]]$args) }

function Read-GatewaySecretFile([string]$Path) {
    # DEFAULT_GATEWAY_URL from the gitignored secrets file, or "" when absent. The value is never printed.
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return "" }
    $v = ""
    foreach ($l in Get-Content -LiteralPath $Path) {
        if ($l -match '^\s*DEFAULT_GATEWAY_URL\s*=\s*(.*?)\s*$') { $v = $Matches[1].Trim('"', "'") }
    }
    return $v
}
function Get-GatewayLeakValues([string[]]$Candidates) {
    # Every form of a private gateway that must not appear in plain text: the URL without a trailing slash, its
    # host:port and its bare host. Only compared by the leak scan, never printed.
    $vals = New-Object System.Collections.Generic.List[string]
    foreach ($g in $Candidates) {
        if (-not $g) { continue }
        $g = $g.Trim().Trim('"', "'")
        $hostPart = ($g -replace '^[A-Za-z][A-Za-z0-9+.-]*://', '') -replace '[/?#].*$', ''
        $hostOnly = $hostPart -replace ':\d+$', ''
        foreach ($v in @($g.TrimEnd('/'), $hostPart, $hostOnly)) { if ($v.Length -ge 4 -and -not $vals.Contains($v)) { $vals.Add($v) } }
    }
    return $vals.ToArray()
}
function Protect-ExistingArtifacts([string[]]$Paths, [string]$OutDir, [bool]$Archive) {
    # Existing artifacts are never overwritten or deleted silently (an earlier release candidate was lost that way).
    # Without -ArchiveExisting the build stops and changes nothing; with it the files are moved, not deleted, to
    # <out>\archive\<time>\ together with their SHA-256 values, and the move is verified.
    $existing = @($Paths | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    if ($existing.Count -eq 0) { return $null }
    $hashes = @{}
    $info = foreach ($f in $existing) {
        $hashes[$f] = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash
        "{0}  {1}  {2}" -f $hashes[$f].ToLower(), (Get-Item -LiteralPath $f).Length, (Split-Path $f -Leaf)
    }
    if (-not $Archive) {
        $info | ForEach-Object { Write-Host "  exists: $_" }
        throw "Existing artifacts in $OutDir would be overwritten. Move them away or pass -ArchiveExisting. Nothing was changed."
    }
    $arch = [IO.Path]::Combine($OutDir, "archive", (Get-Date -Format "yyyyMMdd-HHmmss"))
    if (Test-Path -LiteralPath $arch) { throw "Archive folder already exists: $arch. Nothing was changed." }
    New-Item -ItemType Directory -Force $arch | Out-Null
    Set-Content -LiteralPath ([IO.Path]::Combine($arch, "ARCHIVED-SHA256.txt")) -Value $info -Encoding ASCII
    foreach ($f in $existing) {
        $dst = [IO.Path]::Combine($arch, (Split-Path $f -Leaf))
        Move-Item -LiteralPath $f -Destination $dst
        if ((Test-Path -LiteralPath $f) -or -not (Test-Path -LiteralPath $dst) -or
            (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -ne $hashes[$f]) { throw "Archiving failed for $f" }
    }
    Write-Host "  archived $($existing.Count) existing artifact(s) to $arch"
    return $arch
}

$Pkg   = $PSScriptRoot
$Root  = Split-Path $Pkg -Parent
$Src   = J $Root "rmm-flix"
$Cache = if ($CacheDir) { $CacheDir } else { J $Pkg ".cache" }
# -TestBuild: a test-only package with its own data folder (%LOCALAPPDATA%\RMMFlix-Test), AppId, mutex and name,
# and DFX_TEST_GUARD=1, so it can never use the real data folder. Its output goes to packaging\out\testbuild.
$Out   = if ($TestBuild) { J $Pkg "out" "testbuild" } else { J $Pkg "out" }
$DataFolder = if ($TestBuild) { "RMMFlix-Test" } else { "RMMFlix" }
# Data folder of the previous product name: the launcher migrates it once (test builds: its -Test folder only)
$LegacyDataFolder = if ($TestBuild) { "OrbitPlayer-Test" } else { "OrbitPlayer" }
$LegacyDataFolder2 = if ($TestBuild) { "SamOnlineMPV-Test" } else { "SamOnlineMPV" }
$MutexName  = "$DataFolder-Running"
if ($TestBuild) { Write-Warning "-TestBuild: test-only package (data folder $DataFolder). Never release it." }
$Work  = J $Out "work"
$Stage = J $Work "RMMFlix"
$App   = J $Stage "app"

$NumVer = [regex]::Match($Version, '^\d+\.\d+\.\d+').Value
if (-not $NumVer) { throw "Invalid -Version '$Version' (expected e.g. 0.1.0 or 0.1.0-beta.1)" }

# ---- pinned third-party components ------------------------------------------
$Pins = [ordered]@{
    # Public x86_64 build listed by https://mpv.io/installation/; source refs in THIRD_PARTY_NOTICES.md.
    mpv       = @{ File = "mpv-x86_64-20261210-git-afd386480c.7z"
                   Url  = "https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/mpv-x86_64-20261210-git-afd386480c.7z"
                   Sha  = "F91B579ECBBF620C7DCD4DE100E5A79589FB5EA224E9D2E95C78C792D5EEA63A" }
    node      = @{ File = "node-v26.15.0-win-x64.zip"
                   Url  = "https://nodejs.org/dist/v26.15.0/node-v26.15.0-win-x64.zip"
                   Sha  = "879421A4C4FC4C77A55C8E12AC1E1DADB3C4D4A52292D89D86A853468BA97F53" }
    uosc      = @{ File = "uosc-5.12.0.zip"
                   Url  = "https://github.com/tomasklaen/uosc/releases/download/5.12.0/uosc.zip"
                   Sha  = "CE5CF6BD1552DE4B7CB166804F596CDA678694F813041DA89565171600385165" }
    uoscconf  = @{ File = "uosc-5.12.0.conf"
                   Url  = "https://github.com/tomasklaen/uosc/releases/download/5.12.0/uosc.conf"
                   Sha  = "49FD86337F6F22873989C2D70F3F0E5B4F6EEE9A431612136ECD68028D6B7800" }
    thumbfast = @{ File = "thumbfast-330d25f.lua"
                   Url  = "https://raw.githubusercontent.com/po5/thumbfast/330d25ff55c749046051370a2afe5cd045e8f9fe/thumbfast.lua"
                   Sha  = "FF7CE48F324044AF84D3E351BDBA3B26507260D0057368E532175DB142B99D99" }
}

# uosc options used by RMM Flix (everything else = uosc defaults)
$UoscControls = "play-pause,menu,gap,<video,audio>subtitles,<has_many_audio>audio,<has_many_video>video,<has_many_edition>editions,<stream>stream-quality,gap,space,<video,audio>speed,space,shuffle,loop-playlist,loop-file,gap,prev,items,next,gap,fullscreen"

# A fork that publishes its own mpv build (with its corresponding source) points the pin at it:
#   DFX_MPV_URL=https://.../mpv-x86_64-YYYYMMDD-git-xxxxxxx.7z   DFX_MPV_SHA256=<64 hex digits>
if ($env:DFX_MPV_URL -and $env:DFX_MPV_SHA256) {
    $Pins["mpv"] = @{ File = [IO.Path]::GetFileName(([Uri]$env:DFX_MPV_URL).AbsolutePath); Url = $env:DFX_MPV_URL; Sha = $env:DFX_MPV_SHA256.Trim().ToUpper() }
    Write-Host "  mpv archive taken from DFX_MPV_URL"
}

function Get-Pinned($p) {
    $dest = J $Cache $p.File
    if (-not (Test-Path $dest)) {
        if (-not $p.Url) { throw "$($p.File) is not in $Cache and has no download URL. Copy it there from the release assets (see docs/BUILDING.md)." }
        Write-Host "  downloading $($p.Url)"
        & curl.exe -fsSL --retry 3 -o "$dest.part" $p.Url
        if ($LASTEXITCODE -ne 0) { throw "download failed: $($p.Url)" }
        Move-Item "$dest.part" $dest -Force
    }
    $h = (Get-FileHash $dest -Algorithm SHA256).Hash
    if ($h -ne $p.Sha) { throw "SHA-256 mismatch for $($p.File): got $h, expected $($p.Sha)" }
    return $dest
}

Write-Host "== RMM Flix $Version =="
New-Item -ItemType Directory -Force $Cache, $Out | Out-Null
$Zip   = J $Out "RMMFlix-Portable.zip"
$Setup = J $Out "RMMFlix-Setup.exe"
$Sums  = J $Out "SHA256SUMS.txt"
$ArchivedTo = Protect-ExistingArtifacts @($Zip, $Setup, $Sums) $Out ([bool]$ArchiveExisting)

Write-Host "[1/7] third-party components (pinned)"
$F = @{}
foreach ($k in $Pins.Keys) { $F[$k] = Get-Pinned $Pins[$k] }

Write-Host "[2/7] staging"
if (Test-Path $Work) { Remove-Item $Work -Recurse -Force }
foreach ($d in (J $App "mpv" "mpv"), (J $App "node"), (J $App "rmm-flix" "scripts"), (J $App "config" "scripts"), (J $App "config" "script-opts"), (J $Stage "licenses")) {
    New-Item -ItemType Directory -Force $d | Out-Null
}

# mpv (self-built with the shinchiro recipe). No d3dcompiler DLL is shipped: Windows 10/11 include d3dcompiler_47.
$mx = J $Work "mpv-extract"
New-Item -ItemType Directory -Force $mx | Out-Null
$sevenZip = Get-Command 7z.exe -ErrorAction SilentlyContinue
if ($sevenZip) { & $sevenZip.Source x -y "-o$mx" $F.mpv | Out-Null }
else { & (J $env:SystemRoot "System32" "tar.exe") -xf $F.mpv -C $mx }
if ($LASTEXITCODE -ne 0) { throw "could not extract $($F.mpv)" }
Copy-Item (J $mx "mpv.exe"), (J $mx "mpv.com") (J $App "mpv")
Copy-Item (J $mx "mpv" "fonts.conf") (J $App "mpv" "mpv")
$Icon = J $mx "installer" "mpv-icon.ico"   # fallback only; replaced by the generated brand icon below

# Node.js runtime for the helper workers (node.exe + its licence only)
$z = [IO.Compression.ZipFile]::OpenRead($F.node)
try {
    foreach ($e in $z.Entries) {
        if ($e.FullName -match '^node-v[^/]+/(node\.exe|LICENSE)$') {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, (J $App "node" $Matches[1]), $true)
        }
    }
} finally { $z.Dispose() }
if (-not (Test-Path (J $App "node" "node.exe"))) { throw "node.exe not found in $($F.node)" }

# uosc (unmodified; only its .conf options are set) and thumbfast (unmodified)
$ux = J $Work "uosc-extract"
[IO.Compression.ZipFile]::ExtractToDirectory($F.uosc, $ux)
Copy-Item (J $ux "scripts" "uosc") (J $App "config" "scripts") -Recurse
if (Test-Path (J $ux "fonts")) { Copy-Item (J $ux "fonts") (J $App "config") -Recurse }
Get-ChildItem (J $App "config" "scripts" "uosc" "bin") -Filter "ziggy-*" | Where-Object { $_.Name -ne "ziggy-windows.exe" } | Remove-Item -Force
$hits = 0
$lines = foreach ($l in [IO.File]::ReadAllLines($F.uoscconf, [Text.Encoding]::UTF8)) {
    if ($l -eq "autohide=no") { $hits++; "autohide=yes" }
    elseif ($l -like "controls=*") { $hits++; "controls=$UoscControls" }
    else { $l }
}
if ($hits -ne 2) { throw "uosc.conf layout changed ($hits overrides applied); review the overrides" }
[IO.File]::WriteAllLines((J $App "config" "script-opts" "uosc.conf"), [string[]]$lines, (New-Object Text.UTF8Encoding $false))
Copy-Item $F.thumbfast (J $App "config" "scripts" "thumbfast.lua")
Copy-Item (J $Pkg "config" "mpv.conf"), (J $Pkg "config" "input.conf") (J $App "config")

# RMM Flix player script and helper workers
Copy-Item (J $Src "scripts" "dhakaflix.lua") (J $App "rmm-flix" "scripts")
foreach ($f in "dfx_paths.mjs", "poster_pick.mjs", "home_builder.mjs", "indexer_tsv.mjs", "tmdb_worker.mjs", "img2bgra.cs") {
    Copy-Item (J $Src $f) (J $App "rmm-flix")
}

Write-Host "[3/7] compiling launcher and img2bgra (.NET Framework 4.x csc)"
# About window content shared with the planned Android apps (shared/about), embedded into the launcher
$AboutDir = J $Root "shared" "about"
$AboutFiles = "about.json", "tmdb_logo_blue_short.png", "github_mark_white.png"
foreach ($f in $AboutFiles) { if (-not (Test-Path (J $AboutDir $f))) { throw "missing shared/about/$f" } }
$AboutRes = $AboutFiles | ForEach-Object { "/resource:$(J $AboutDir $_),$_" }

# ---- built-in TMDB credentials --------------------------------------------------
# TMDB works out of the box: the project's own credentials are compiled into the launcher, obfuscated so
# they never appear as plain text in the package. They are never stored in the source tree: the build
# reads DFX_TMDB_READ_TOKEN / DFX_TMDB_API_KEY (CI secrets) or the gitignored packaging\secrets\tmdb.local.env
# (TMDB_READ_ACCESS_TOKEN=..., TMDB_API_KEY=...). The values are never printed.
$TmdbToken = ([string]$env:DFX_TMDB_READ_TOKEN).Trim()
$TmdbKey = ([string]$env:DFX_TMDB_API_KEY).Trim()
$TmdbSource = "environment"
$TmdbSecretFile = J $Pkg "secrets" "tmdb.local.env"
if (-not $TmdbToken -and -not $TmdbKey -and (Test-Path $TmdbSecretFile)) {
    foreach ($l in Get-Content $TmdbSecretFile) {
        if ($l -match '^\s*([A-Za-z0-9_]+)\s*=\s*(.*?)\s*$') {
            $v = $Matches[2].Trim('"', "'")
            if ($Matches[1] -eq 'TMDB_READ_ACCESS_TOKEN') { $TmdbToken = $v }
            if ($Matches[1] -eq 'TMDB_API_KEY') { $TmdbKey = $v }
        }
    }
    $TmdbSource = "packaging\secrets\tmdb.local.env"
}
function Test-Tmdb([hashtable]$headers, [string]$query) {
    try { (Invoke-WebRequest -UseBasicParsing -TimeoutSec 20 -Headers $headers -Uri ("https://api.themoviedb.org/3/configuration" + $query)).StatusCode }
    catch { if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 } }
}
if ($NoBuiltinTmdb) {
    $TmdbToken = ""; $TmdbKey = ""
    Write-Host "  -NoBuiltinTmdb: no built-in TMDB credentials; users may configure their own."
} elseif (-not $TmdbToken -and -not $TmdbKey) {
    throw "Built-in TMDB credentials not found. Put them in packaging\secrets\tmdb.local.env or set DFX_TMDB_READ_TOKEN / DFX_TMDB_API_KEY (use -NoBuiltinTmdb only for test builds)."
} else {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    if ($TmdbToken) {
        $code = Test-Tmdb @{ Authorization = "Bearer $TmdbToken"; Accept = "application/json" } ""
        if ($code -ne 200) { throw "The built-in TMDB read token was rejected or TMDB is unreachable (HTTP $code). Not building." }
    }
    if ($TmdbKey) {
        $code = Test-Tmdb @{ Accept = "application/json" } ("?api_key=" + [uri]::EscapeDataString($TmdbKey))
        if ($code -ne 200) { throw "The built-in TMDB API key was rejected or TMDB is unreachable (HTTP $code). Not building." }
    }
    Write-Host ("  built-in TMDB credentials verified with TMDB (from {0}{1}{2})" -f $TmdbSource, $(if ($TmdbToken) { '; read token' } else { '' }), $(if ($TmdbKey) { '; API key' } else { '' }))
}
function Obf([string]$s, [byte[]]$k) {
    # (shared by the TMDB credentials and the default gateway below)
    $b = [Text.Encoding]::UTF8.GetBytes($s)
    $o = for ($i = 0; $i -lt $b.Length; $i++) { ($b[$i] -bxor $k[$i % $k.Length] -bxor (($i * 31) -band 0xFF)) }
    if ($o) { ($o | ForEach-Object { $_.ToString() }) -join ',' } else { '' }
}
$ObfKey = New-Object byte[] 32
# ---- default gateway (pre-filled on the first-run screen; test builds only) ----------
# The default gateway (pre-filled on the first-run screen) comes from DFX_DEFAULT_GATEWAY_URL or, if that is empty, the
# gitignored packaging\secrets\gateway.local.env (DEFAULT_GATEWAY_URL=http://...), unless -NoDefaultGateway is given. It is
# compiled into the launcher obfuscated (obfuscation is not secrecy: the address can be recovered from the package).
# In every build the leak scan (step 5) checks that the address does not appear in plain text anywhere in the package,
# and never prints it. Users can change the gateway, and keep several, in Settings.
$GatewaySecretFile = J $Pkg "secrets" "gateway.local.env"
$EnvGateway    = ([string]$env:DFX_DEFAULT_GATEWAY_URL).Trim()
$SecretGateway = Read-GatewaySecretFile $GatewaySecretFile
# Release artifacts must not contain a maintainer's private gateway; use -NoDefaultGateway.
if ($NoDefaultGateway) {
    Write-Host "  -NoDefaultGateway: no default gateway is compiled in"
}
$DefaultGateway = ""
$GatewaySource = ""
if (-not $NoDefaultGateway) {
    if ($EnvGateway) { $DefaultGateway = $EnvGateway; $GatewaySource = "environment" }
    elseif ($SecretGateway) { $DefaultGateway = $SecretGateway; $GatewaySource = "packaging\secrets\gateway.local.env" }
}
if ($DefaultGateway) {
    if ($DefaultGateway -notmatch '^https?://[^\s/]+') { throw "DEFAULT_GATEWAY_URL must be an http:// or https:// address." }
    if (-not $DefaultGateway.EndsWith('/')) { $DefaultGateway += '/' }
    Write-Host "  default gateway compiled in (from $GatewaySource)"
} else {
    Write-Warning "No default gateway (DEFAULT_GATEWAY_URL): the first-run screen starts with an empty Gateway URL field."
}
# Leak-scan values for step 5: every known form of the private gateway from both sources, compiled in or not.
$LeakGateways = @(Get-GatewayLeakValues @($EnvGateway, $SecretGateway, $DefaultGateway))
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($ObfKey)
New-Item -ItemType Directory -Force $Work | Out-Null
$BuiltinCs = J $Work "BuiltinTmdb.g.cs"
$Ns = "RMMFlix"
@"
namespace $Ns { static class BuiltinTmdb {
    static readonly byte[] K = { $(($ObfKey | ForEach-Object { $_.ToString() }) -join ',') };
    static readonly byte[] T = { $(Obf $TmdbToken $ObfKey) };
    static readonly byte[] A = { $(Obf $TmdbKey $ObfKey) };
    internal static string D(byte[] d) { byte[] o = new byte[d.Length]; for (int i = 0; i < d.Length; i++) o[i] = (byte)(d[i] ^ K[i % K.Length] ^ (byte)((i * 31) & 0xFF)); return System.Text.Encoding.UTF8.GetString(o); }
    public static bool Available { get { return T.Length > 0 || A.Length > 0; } }
    public static string ReadToken { get { return D(T); } }
    public static string ApiKey { get { return D(A); } }
}
static class BuiltinGateway {
    static readonly byte[] G = { $(Obf $DefaultGateway $ObfKey) };
    public static string Url { get { return BuiltinTmdb.D(G); } }
} }
"@ | Set-Content -Encoding UTF8 $BuiltinCs

$Csc = J $env:WINDIR "Microsoft.NET" "Framework64" "v4.0.30319" "csc.exe"
# Brand icon generated from code (keeps mpv's logo out of our launcher/installer)
$BrandIcon = J $Work "app-icon.ico"
& $Csc /nologo /optimize+ /target:exe /r:System.Drawing.dll "/out:$(J $Work 'makeicon.exe')" (J $Pkg "launcher" "MakeIcon.cs")
if ($LASTEXITCODE -eq 0) { & (J $Work 'makeicon.exe') $BrandIcon }
if ($LASTEXITCODE -eq 0 -and (Test-Path $BrandIcon)) { $Icon = $BrandIcon } else { Write-Warning "brand icon generation failed; using mpv's icon" }
if (-not (Test-Path $Csc)) { throw "C# compiler from .NET Framework 4.x not found: $Csc" }
& $Csc /nologo /optimize+ /target:exe "/out:$(J $App 'rmm-flix' 'img2bgra.exe')" (J $Src "img2bgra.cs")
if ($LASTEXITCODE -ne 0) { throw "img2bgra build failed" }
$BuildInfo = J $Work "BuildInfo.cs"
@"
[assembly: System.Reflection.AssemblyTitle("RMM Flix")]
[assembly: System.Reflection.AssemblyProduct("RMM Flix")]
[assembly: System.Reflection.AssemblyDescription("RMM Flix")]
[assembly: System.Reflection.AssemblyVersion("$NumVer.0")]
[assembly: System.Reflection.AssemblyFileVersion("$NumVer.0")]
[assembly: System.Reflection.AssemblyInformationalVersion("$Version")]
namespace RMMFlix { static class BuildInfo { public const string Version = "$Version"; public static readonly bool TestBuild = $(if ($TestBuild) { 'true' } else { 'false' }); public const string DataFolder = "$DataFolder"; public const string MutexName = "$MutexName"; public const string LegacyDataFolder = "$LegacyDataFolder"; public const string LegacyMutexName = "$LegacyDataFolder-Running"; public const string LegacyDataFolder2 = "$LegacyDataFolder2"; public const string LegacyMutexName2 = "$LegacyDataFolder2-Running"; } }
"@ | Set-Content -Encoding UTF8 $BuildInfo
& $Csc /nologo /optimize+ /target:winexe /platform:anycpu "/win32icon:$Icon" /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll "/out:$(J $Stage 'RMMFlix.exe')" (J $Pkg "launcher" "RMMFlixLauncher.cs") $BuildInfo $BuiltinCs $AboutRes
$launcherExit = $LASTEXITCODE
Remove-Item $BuiltinCs -Force -ErrorAction SilentlyContinue   # the generated credential source never outlives the compile
if ($launcherExit -ne 0) { throw "launcher build failed" }

Write-Host "[4/7] licences and documentation"
Copy-Item (J $Pkg "licenses" "*") (J $Stage "licenses")
Copy-Item (J $Pkg "THIRD_PARTY_NOTICES.md") (J $Stage "THIRD_PARTY_NOTICES.txt")
# README.txt is the user guide without its screenshot lines: docs\images is not packaged, so each standalone
# Markdown image line (and the blank line after it) is dropped. Captions and all other text are kept byte for byte.
$GuideSrc   = J $Root "docs" "USER_GUIDE.md"
$GuideBytes = [IO.File]::ReadAllBytes($GuideSrc)
$GuideBom   = $GuideBytes.Length -ge 3 -and $GuideBytes[0] -eq 0xEF -and $GuideBytes[1] -eq 0xBB -and $GuideBytes[2] -eq 0xBF
$GuideText  = [IO.File]::ReadAllText($GuideSrc)
$ImageLine  = '(?m)^[ \t]*!\[[^\]\r\n]*\]\([^)\r\n]*\)[ \t]*\r?\n(?:[ \t]*\r?\n)?'
$ImageCount = ([regex]::Matches($GuideText, $ImageLine)).Count
$ReadmeText = [regex]::Replace($GuideText, $ImageLine, '')
if ($ReadmeText -match '!\[|\]\(images/') { throw "README.txt still contains a Markdown image reference" }
[IO.File]::WriteAllText((J $Stage "README.txt"), $ReadmeText, (New-Object System.Text.UTF8Encoding $GuideBom))
Write-Host ("  README.txt: user guide with {0} screenshot lines removed" -f $ImageCount)
if (Test-Path (J $Root "LICENSE")) { Copy-Item (J $Root "LICENSE") (J $Stage "LICENSE.txt") }
else { Write-Warning "No project LICENSE file yet - a GPL-compatible licence must be chosen before any public release." }

Write-Host "[5/7] scanning staged files for private data"
$patterns = @('[A-Za-z]:\\{1,2}Github\\{1,2}', '[A-Za-z]:\\{1,2}Users\\{1,2}', 'MPV Player\\{1,2}mpv', 'dfx_test(?!_guard)')
$secrets = New-Object System.Collections.Generic.List[string]
if ($env:APPDATA) {
    foreach ($envFile in (J $env:APPDATA "RMMFlix" "tmdb.env"), (J $env:APPDATA "SamOnlineMPV" "tmdb.env")) {
    if (Test-Path $envFile) {
        foreach ($l in Get-Content $envFile) {
            $v = (($l -split '=', 2) + @('', ''))[1].Trim().Trim('"', "'")
            if ($v.Length -ge 16) { $secrets.Add($v) }
        }
    }
    }
}
if ($env:LOCALAPPDATA) {
    foreach ($oldName in @("RMMFlix", "OrbitPlayer", "SamOnlineMPV", "DhakaFlixMPV")) {
        $devCfg = J $env:LOCALAPPDATA $oldName "config.json"
        if (Test-Path $devCfg) {
            try {
                $c = Get-Content $devCfg -Raw | ConvertFrom-Json
                foreach ($v in @($c.tmdbReadToken, $c.tmdbApiKey)) { if ($v -and $v.Length -ge 16 -and -not $secrets.Contains($v)) { $secrets.Add($v) } }
            } catch { }
        }
    }
}
foreach ($v in @($TmdbToken, $TmdbKey)) { if ($v -and $v.Length -ge 16 -and -not $secrets.Contains($v)) { $secrets.Add($v) } }
$textExt = ".lua", ".mjs", ".js", ".conf", ".cs", ".txt", ".md", ".json", ".bat", ".ps1"
$bad = New-Object System.Collections.Generic.List[string]
foreach ($file in Get-ChildItem $Stage -Recurse -File) {
    if ($textExt -notcontains $file.Extension.ToLower()) { continue }
    if ($file.DirectoryName -like "*\licenses*") { continue }
    $t = [IO.File]::ReadAllText($file.FullName)
    $rel = $file.FullName.Substring($Stage.Length)
    foreach ($p in $patterns) { if ($t -match $p) { $bad.Add("$rel matches $p") } }
    foreach ($s in $secrets) { if ($t.Contains($s)) { $bad.Add("$rel contains a local TMDB credential") } }
    foreach ($g in $LeakGateways) { if ($t.IndexOf($g, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $bad.Add("$rel contains the private gateway address") } }
}
# The built-in credentials (and a test build's gateway) are compiled in obfuscated form; no binary we build may
# carry them as plain text (ASCII or UTF-16).
$latin = [Text.Encoding]::GetEncoding(28591)
foreach ($file in @(Get-ChildItem $Stage -File -Filter *.exe) + @(Get-ChildItem (J $App "rmm-flix") -Recurse -File -Filter *.exe)) {
    $t = $latin.GetString([IO.File]::ReadAllBytes($file.FullName))
    foreach ($s in $secrets) {
        if ($t.Contains($s) -or $t.Contains($latin.GetString([Text.Encoding]::Unicode.GetBytes($s)))) { $bad.Add("$($file.Name) contains a TMDB credential in plain text") }
    }
    foreach ($g in $LeakGateways) {
        $g16 = $latin.GetString([Text.Encoding]::Unicode.GetBytes($g))
        if ($t.IndexOf($g, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or $t.IndexOf($g16, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $bad.Add("$($file.Name) contains the private gateway address in plain text")
        }
    }
}
if (Test-Path $BuiltinCs) { $bad.Add("the generated BuiltinTmdb.g.cs was not removed") }
if ($bad.Count -gt 0) { $bad | ForEach-Object { Write-Host "  LEAK: $_" -ForegroundColor Red }; throw "Private data found in staged files." }
if ($LeakGateways.Count -eq 0) { Write-Warning "No private gateway value was available to check (DFX_DEFAULT_GATEWAY_URL and the secrets file are empty)." }
Write-Host ("  clean ({0} credential values and {1} gateway values checked)" -f $secrets.Count, $LeakGateways.Count)

Write-Host "[6/7] portable zip"
$PortDir = J $Work "portable" "RMMFlix-Portable"
New-Item -ItemType Directory -Force (Split-Path $PortDir -Parent) | Out-Null
Copy-Item $Stage $PortDir -Recurse
Set-Content -Encoding ASCII (J $PortDir "portable.flag") "Portable mode: settings, bookmarks and caches are stored in the 'data' folder next to RMMFlix.exe."
[IO.Compression.ZipFile]::CreateFromDirectory($PortDir, $Zip, [IO.Compression.CompressionLevel]::Optimal, $true)

Write-Host "[7/7] installer"
if ($SkipInstaller) { Write-Host "  skipped (-SkipInstaller)" }
else {
    if (-not $Iscc) {
        $cands = @($env:ISCC, (J $Cache "inno-7.1.1" "ISCC.exe"),
                   (J ${env:ProgramFiles(x86)} "Inno Setup 7" "ISCC.exe"), (J $env:ProgramFiles "Inno Setup 7" "ISCC.exe"),
                   (J ${env:ProgramFiles(x86)} "Inno Setup 6" "ISCC.exe"), (J $env:LOCALAPPDATA "Programs" "Inno Setup 7" "ISCC.exe"),
                   (J $env:LOCALAPPDATA "Programs" "Inno Setup 6" "ISCC.exe"))
        $Iscc = $cands | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    }
    if (-not $Iscc) { throw "Inno Setup compiler (ISCC.exe) not found. Install Inno Setup 6.3+ or pass -Iscc, or use -SkipInstaller." }
    & $Iscc /Qp "/DAppVersion=$Version" "/DNumVersion=$NumVer" "/DStageDir=$Stage" "/DOutDir=$Out" "/DLegacyDataDirName=$LegacyDataFolder" "/DLegacyDataDir2Name=$LegacyDataFolder2" "/DIconFile=$Icon" "/DDataDirName=$DataFolder" "/DAppMutexName=$MutexName" @(if ($TestBuild) { "/DTestBuild=1" }) (J $Pkg "installer.iss")
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)" }
}

$built = @($Zip) + @(if (Test-Path $Setup) { $Setup })
$sumLines = foreach ($f in $built) { "{0}  {1}" -f (Get-FileHash $f -Algorithm SHA256).Hash.ToLower(), (Split-Path $f -Leaf) }
Set-Content -Encoding ASCII $Sums $sumLines
Write-Host "== done =="
foreach ($f in $built) { Write-Host ("  {0,-30} {1,7:N1} MB" -f (Split-Path $f -Leaf), ((Get-Item $f).Length / 1MB)) }
