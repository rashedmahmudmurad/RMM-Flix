# Exact 1:1 pixel crops: Clone/DrawImageUnscaled only, never interpolate or resize.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$imageDir = Join-Path $PSScriptRoot '../docs/images/step7'
foreach ($stage in @('before', 'after')) {
    $source = [Drawing.Bitmap]::FromFile((Join-Path $imageDir ($stage + '.png')))
    try {
        if ($source.Width -ne 2560 -or $source.Height -ne 1440) { throw 'This crop fixture requires 2560x1440 captures' }
        $card = if ($stage -eq 'before') { New-Object Drawing.Rectangle 48,862,192,44 } else { New-Object Drawing.Rectangle 68,1076,192,44 }
        $row = if ($stage -eq 'before') { New-Object Drawing.Rectangle 44,568,384,64 } else { New-Object Drawing.Rectangle 58,712,384,64 }
        foreach ($entry in @(@('card',$card), @('row',$row))) {
            $crop = $source.Clone($entry[1], [Drawing.Imaging.PixelFormat]::Format32bppArgb)
            try { $crop.Save((Join-Path $imageDir ($stage + '-' + $entry[0] + '.png')), [Drawing.Imaging.ImageFormat]::Png) }
            finally { $crop.Dispose() }
        }
    } finally { $source.Dispose() }
}
foreach ($kind in @('card','row')) {
    $before = [Drawing.Bitmap]::FromFile((Join-Path $imageDir ('before-' + $kind + '.png')))
    $after = [Drawing.Bitmap]::FromFile((Join-Path $imageDir ('after-' + $kind + '.png')))
    $canvas = New-Object Drawing.Bitmap $before.Width,($before.Height * 2 + 48)
    $graphics = [Drawing.Graphics]::FromImage($canvas)
    $font = New-Object Drawing.Font 'Segoe UI',12,([Drawing.FontStyle]::Regular),([Drawing.GraphicsUnit]::Pixel)
    try {
        $graphics.Clear([Drawing.Color]::FromArgb(20,20,20))
        $graphics.DrawString('Before - 100%', $font, [Drawing.Brushes]::White, 0, 2)
        $graphics.DrawImageUnscaled($before, 0, 24)
        $graphics.DrawString('After - 100%', $font, [Drawing.Brushes]::White, 0, ($before.Height + 26))
        $graphics.DrawImageUnscaled($after, 0, ($before.Height + 48))
        $canvas.Save((Join-Path $imageDir ($kind + '-comparison.png')), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $font.Dispose(); $graphics.Dispose(); $canvas.Dispose(); $before.Dispose(); $after.Dispose() }
}
Write-Output 'Native-size card and row crops: PASS (no resizing)'
