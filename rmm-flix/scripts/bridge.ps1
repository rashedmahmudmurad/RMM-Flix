param(
    [ValidateSet('mkdir', 'clipboard')][string]$Action,
    [string]$Value
)
$ErrorActionPreference = 'Stop'
if ($Action -eq 'mkdir') {
    [System.IO.Directory]::CreateDirectory($Value) | Out-Null
} else {
    Set-Clipboard -Value $Value
}
