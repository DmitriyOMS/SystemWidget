# Builds logo.ico (16-256 px) from the same geometry as logo.svg.
param([string]$Output = (Join-Path $PSScriptRoot 'logo.ico'), [string]$PreviewDir)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-LogoBitmap([int]$size) {
    $bitmap = New-Object Drawing.Bitmap($size, $size, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bitmap)
    $g.SmoothingMode = 'AntiAlias'
    $g.PixelOffsetMode = 'HighQuality'
    $g.ScaleTransform($size / 512, $size / 512)

    # Tile: rounded square with a thin border (border dropped at tiny sizes).
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $x = 8; $y = 8; $w = 496; $d = 224
    $path.AddArc($x, $y, $d, $d, 180, 90)
    $path.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $path.AddArc($x + $w - $d, $y + $w - $d, $d, $d, 0, 90)
    $path.AddArc($x, $y + $w - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $brush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(24, 29, 40))
    $g.FillPath($brush, $path)
    if ($size -ge 32) {
        $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(44, 52, 68), 8)
        $g.DrawPath($pen, $path)
        $pen.Dispose()
    }

    # Gauge: centre (256, 290), radius 150, 44 px wide; blue - amber - red.
    $rect = New-Object Drawing.RectangleF(106, 140, 300, 300)
    foreach ($segment in @(
            @{ Color = @(96, 170, 255); Start = 150; Sweep = 162 },
            @{ Color = @(240, 184, 76); Start = 317.5; Sweep = 30 },
            @{ Color = @(242, 104, 92); Start = 353; Sweep = 37 })) {
        $c = $segment.Color
        $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb($c[0], $c[1], $c[2]), 44)
        $g.DrawArc($pen, $rect, $segment.Start, $segment.Sweep)
        $pen.Dispose()
    }

    # Needle and hub.
    $light = [Drawing.Color]::FromArgb(231, 237, 246)
    $pen = New-Object Drawing.Pen($light, 22)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $g.DrawLine($pen, 256, 290, 320, 186)
    $pen.Dispose()
    $hub = New-Object Drawing.SolidBrush($light)
    $g.FillEllipse($hub, 228, 262, 56, 56)
    $g.FillEllipse($brush, 246, 280, 20, 20)

    $hub.Dispose(); $brush.Dispose(); $path.Dispose(); $g.Dispose()
    $bitmap
}

# Classic DIB entry (works everywhere, including System.Drawing.Icon in .NET Framework).
function Get-DibBytes($bitmap) {
    $size = $bitmap.Width
    $stream = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter($stream)
    $writer.Write([int]40); $writer.Write([int]$size); $writer.Write([int]($size * 2))
    $writer.Write([int16]1); $writer.Write([int16]32); $writer.Write([int]0)
    $writer.Write([int]($size * $size * 4)); $writer.Write([int]0); $writer.Write([int]0)
    $writer.Write([int]0); $writer.Write([int]0)
    for ($row = $size - 1; $row -ge 0; $row--) {
        for ($col = 0; $col -lt $size; $col++) {
            $p = $bitmap.GetPixel($col, $row)
            $writer.Write([byte]$p.B); $writer.Write([byte]$p.G); $writer.Write([byte]$p.R); $writer.Write([byte]$p.A)
        }
    }
    $maskStride = [int]([Math]::Ceiling($size / 32) * 4)
    $writer.Write((New-Object byte[] ($maskStride * $size)))
    $writer.Flush()
    $stream.ToArray()
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$images = foreach ($size in $sizes) {
    $bitmap = New-LogoBitmap $size
    if ($PreviewDir) {
        [void](New-Item -ItemType Directory -Force -Path $PreviewDir)
        $bitmap.Save((Join-Path $PreviewDir "logo-$size.png"), [Drawing.Imaging.ImageFormat]::Png)
    }
    if ($size -eq 256) {
        $png = New-Object IO.MemoryStream
        $bitmap.Save($png, [Drawing.Imaging.ImageFormat]::Png)
        $data = $png.ToArray()
    } else {
        $data = Get-DibBytes $bitmap
    }
    $bitmap.Dispose()
    , @{ Size = $size; Data = $data }
}

$stream = New-Object IO.MemoryStream
$writer = New-Object IO.BinaryWriter($stream)
$writer.Write([int16]0); $writer.Write([int16]1); $writer.Write([int16]$images.Count)
$offset = 6 + 16 * $images.Count
foreach ($image in $images) {
    $dimension = if ($image.Size -ge 256) { 0 } else { $image.Size }
    $writer.Write([byte]$dimension); $writer.Write([byte]$dimension)
    $writer.Write([byte]0); $writer.Write([byte]0)
    $writer.Write([int16]1); $writer.Write([int16]32)
    $writer.Write([int]$image.Data.Length); $writer.Write([int]$offset)
    $offset += $image.Data.Length
}
foreach ($image in $images) { $writer.Write([byte[]]$image.Data) }
$writer.Flush()
[IO.File]::WriteAllBytes($Output, $stream.ToArray())
Write-Output "$Output ($($images.Count) sizes, $($stream.Length) bytes)"
