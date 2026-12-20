param([string]$InitialDirectory)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
Add-Type -AssemblyName System.Windows.Forms
$picker = New-Object System.Windows.Forms.FolderBrowserDialog
try {
    $picker.Description = 'Choose the RMM Flix download folder'
    $picker.ShowNewFolderButton = $true
    if ([System.IO.Directory]::Exists($InitialDirectory)) { $picker.SelectedPath = $InitialDirectory }
    if ($picker.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        @{ dir = $picker.SelectedPath } | ConvertTo-Json -Compress
    } else { @{ cancelled = $true } | ConvertTo-Json -Compress }
} finally { $picker.Dispose() }
