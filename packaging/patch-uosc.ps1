param([Parameter(Mandatory=$true)][string]$MainLua)
$ErrorActionPreference = 'Stop'
# uosc 5.12.0 reads runtime script-opts but does not recompute state.scale there.
# Retain upstream license/header. This is the complete RMM Flix source modification.
$text = [IO.File]::ReadAllText($MainLua)
$pattern = '(?m)^(\s*)update_config\(\)(\r?\n)(\s*)update_human_times\(\)'
if ([regex]::Matches($text, $pattern).Count -ne 1) { throw 'Unexpected uosc options hook; review pinned source' }
$text = [regex]::Replace($text, $pattern, '${1}update_config()${2}${1}update_display_dimensions() -- RMM Flix 2026-12-20: runtime scale / DPI${2}${3}update_human_times()')
[IO.File]::WriteAllText($MainLua, $text, (New-Object Text.UTF8Encoding $false))
