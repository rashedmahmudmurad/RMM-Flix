param(
    [ValidateSet('mkdir')][string]$Action,
    [string]$Value
)
$ErrorActionPreference = 'Stop'
if ($Action -eq 'mkdir') {
    [System.IO.Directory]::CreateDirectory($Value) | Out-Null
}
