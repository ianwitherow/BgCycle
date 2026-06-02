# Regenerates BgCycle.ico from BgCycle icon.png.
# Run this whenever you update the source PNG; commit both files.

Add-Type -AssemblyName System.Drawing

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PngPath   = Join-Path $ScriptDir 'BgCycle icon.png'
$IcoPath   = Join-Path $ScriptDir 'BgCycle.ico'

if (-not (Test-Path $PngPath)) { throw "Source not found: $PngPath" }

$sizes = 16, 32, 48, 64, 128, 256
$payloads = New-Object 'System.Collections.Generic.List[byte[]]'
$src = [System.Drawing.Image]::FromFile($PngPath)
try {
    foreach ($s in $sizes) {
        $bmp = New-Object System.Drawing.Bitmap $s, $s, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            $g.InterpolationMode  = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.PixelOffsetMode    = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $g.SmoothingMode      = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
            $g.DrawImage($src, 0, 0, $s, $s)
        } finally { $g.Dispose() }
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        $payloads.Add($ms.ToArray())
        $ms.Dispose()
    }
} finally { $src.Dispose() }

$count  = $sizes.Count
$offset = 6 + (16 * $count)
$fs = [System.IO.File]::Create($IcoPath)
$bw = New-Object System.IO.BinaryWriter $fs
try {
    $bw.Write([uint16]0)        # reserved
    $bw.Write([uint16]1)        # type = icon
    $bw.Write([uint16]$count)
    for ($i = 0; $i -lt $count; $i++) {
        $s   = $sizes[$i]
        $len = $payloads[$i].Length
        $bw.Write([byte]($(if ($s -ge 256) { 0 } else { $s })))  # width (0 means 256)
        $bw.Write([byte]($(if ($s -ge 256) { 0 } else { $s })))  # height
        $bw.Write([byte]0)      # color palette
        $bw.Write([byte]0)      # reserved
        $bw.Write([uint16]1)    # planes
        $bw.Write([uint16]32)   # bpp
        $bw.Write([uint32]$len)
        $bw.Write([uint32]$offset)
        $offset += $len
    }
    foreach ($p in $payloads) { $bw.Write($p) }
} finally {
    $bw.Dispose()
    $fs.Dispose()
}

"Wrote $IcoPath ($((Get-Item $IcoPath).Length) bytes, sizes: $($sizes -join ', '))"
