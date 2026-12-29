$script:IUKQualityMetricsSource = Join-Path $PSScriptRoot 'ImageMetrics.cs'
$script:IUKQualityMetricsLoadAttempted = $false
$script:IUKQualityDrawingAvailable = $false

function Get-IUKNormalizedStem {
    param([Parameter(Mandatory)][string]$Path)

    [IO.Path]::GetFileNameWithoutExtension($Path) -replace '(?:_x[234]|_upscaled|_comfy_xpu|_realesrgan|_anime4k|_realcugan)+\z', ''
}

function Find-IUKImagePairs {
    param(
        [Parameter(Mandatory)][string]$ReferenceDir,
        [Parameter(Mandatory)][string]$UpscaledDir
    )

    $extensions = '.png', '.jpg', '.jpeg', '.webp', '.bmp'
    $reference = Get-Item -LiteralPath $ReferenceDir -ErrorAction Stop
    $upscaled = Get-Item -LiteralPath $UpscaledDir -ErrorAction Stop
    foreach ($directory in $reference, $upscaled) {
        if ($directory -isnot [IO.DirectoryInfo]) {
            throw "'$($directory.PSPath)' is not a filesystem directory."
        }
    }

    $referenceFiles = @(Get-ChildItem -LiteralPath $reference.FullName -File -Force -ErrorAction Stop |
        Where-Object { $_.Extension -in $extensions } | Sort-Object -Property Name -CaseSensitive)
    $upscaledFiles = @(Get-ChildItem -LiteralPath $upscaled.FullName -File -Force -ErrorAction Stop |
        Where-Object { $_.Extension -in $extensions } | Sort-Object -Property Name -CaseSensitive)

    $referenceByStem = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $referenceFiles) {
        [void]$referenceByStem.TryAdd((Get-IUKNormalizedStem -Path $file.Name), $file.FullName)
    }

    # Every upscaled variant can use the same reference. The first reference by name wins a tie.
    $matched = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $unmatchedUpscaled = [Collections.Generic.List[string]]::new()
    $pairs = @(foreach ($file in $upscaledFiles) {
        $stem = Get-IUKNormalizedStem -Path $file.Name
        $referencePath = $null
        if ($referenceByStem.TryGetValue($stem, [ref]$referencePath)) {
            [void]$matched.Add($referencePath)
            [pscustomobject]@{
                Stem = $stem
                ReferencePath = $referencePath
                UpscaledPath = $file.FullName
            }
        } else {
            $unmatchedUpscaled.Add($file.FullName)
        }
    })

    [pscustomobject]@{
        Pairs = $pairs
        UnmatchedReference = @(foreach ($file in $referenceFiles) {
            if (-not $matched.Contains($file.FullName)) { $file.FullName }
        })
        UnmatchedUpscaled = $unmatchedUpscaled.ToArray()
    }
}

function Initialize-IUKQualityMetrics {
    if ($script:IUKQualityMetricsLoadAttempted) { return }
    $script:IUKQualityMetricsLoadAttempted = $true

    try {
        if ($null -eq ('System.Drawing.Bitmap' -as [type])) {
            Add-Type -AssemblyName System.Drawing.Common -ErrorAction Stop
        }
        $probe = [System.Drawing.Bitmap]::new(1, 1)
        $probe.Dispose()
        $script:IUKQualityDrawingAvailable = $true

        if ($null -eq ('ImageUpscaleKit.Metrics.ImageMetricsCalculator' -as [type])) {
            $drawingAssembly = [System.Drawing.Bitmap].Assembly.Location
            $references = @(
                Get-ChildItem -LiteralPath (Join-Path $PSHOME 'ref') -Filter '*.dll' -File -ErrorAction Stop |
                    Where-Object Name -ne ([IO.Path]::GetFileName($drawingAssembly)) |
                    Select-Object -ExpandProperty FullName
                $drawingAssembly
            )
            Add-Type -Path $script:IUKQualityMetricsSource -ReferencedAssemblies $references -ErrorAction Stop
        }
    } catch {
        Write-Verbose "Could not initialize the C# metrics calculator. $($_.Exception.Message)"
    }
}

function Read-IUKPngPixels {
    param([string]$Path)

    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    $compressed = [IO.MemoryStream]::new()
    try {
        if ([BitConverter]::ToString($reader.ReadBytes(8)) -ne '89-50-4E-47-0D-0A-1A-0A') {
            throw "Invalid PNG signature in '$Path'."
        }
        $width = 0
        $height = 0
        $palette = $null
        while ($reader.BaseStream.Position -lt $reader.BaseStream.Length) {
            $length = [Net.IPAddress]::NetworkToHostOrder($reader.ReadInt32())
            $chunk = [Text.Encoding]::ASCII.GetString($reader.ReadBytes(4))
            if ($length -lt 0 -or $reader.BaseStream.Length - $reader.BaseStream.Position -lt ($length + 4L)) {
                throw "Invalid PNG chunk in '$Path'."
            }

            $chunkEnd = $reader.BaseStream.Position + $length + 4L
            switch -CaseSensitive ($chunk) {
                'IHDR' {
                    if ($length -ne 13) { throw "Invalid PNG header in '$Path'." }
                    $width = [Net.IPAddress]::NetworkToHostOrder($reader.ReadInt32())
                    $height = [Net.IPAddress]::NetworkToHostOrder($reader.ReadInt32())
                    $depth = $reader.ReadByte()
                    $colorType = $reader.ReadByte()
                    $compression = $reader.ReadByte()
                    $filterMethod = $reader.ReadByte()
                    $interlace = $reader.ReadByte()
                    if ($compression -ne 0 -or $filterMethod -ne 0 -or $interlace -gt 1) {
                        throw "Unsupported PNG encoding in '$Path'."
                    }
                }
                'PLTE' {
                    if ($length -gt 768 -or $length % 3 -ne 0) { throw "Invalid PNG palette in '$Path'." }
                    $palette = $reader.ReadBytes($length)
                }
                'IDAT' { $compressed.Write($reader.ReadBytes($length), 0, $length) }
            }
            $reader.BaseStream.Position = $chunkEnd
            if ($chunk -ceq 'IEND') { break }
        }

        $pixelCount = [long]$width * $height
        if ($width -le 0 -or $height -le 0 -or $pixelCount * 3.0 -gt [int]::MaxValue -or $compressed.Length -lt 6) {
            throw "Invalid PNG dimensions or pixel data in '$Path'."
        }
        $channels = switch ($colorType) {
            0 { 1 }
            2 { 3 }
            3 { 1 }
            4 { 2 }
            6 { 4 }
            default { throw "Unsupported PNG color type in '$Path'." }
        }
        if (($depth -notin 8, 16 -and ($colorType -notin 0, 3 -or $depth -notin 1, 2, 4)) -or
            ($colorType -eq 3 -and ($depth -eq 16 -or $null -eq $palette))) {
            throw "Unsupported PNG bit depth or missing palette in '$Path'."
        }

        # Skip the zlib header so DeflateStream also works in PowerShell 7.0.
        $compressed.Position = 0
        $cmf = $compressed.ReadByte()
        $flags = $compressed.ReadByte()
        if (($cmf -band 15) -ne 8 -or ($cmf -shr 4) -gt 7 -or
            (($cmf * 256 + $flags) % 31) -ne 0 -or ($flags -band 32)) {
            throw "Unsupported PNG compression in '$Path'."
        }
        $inflater = [IO.Compression.DeflateStream]::new($compressed, [IO.Compression.CompressionMode]::Decompress, $true)
        $scanlines = [IO.BinaryReader]::new($inflater)
        try {
            $pixels = [byte[]]::new([int]($pixelCount * 3))
            $bitsPerPixel = $channels * $depth
            $filterStride = [int][math]::Ceiling($bitsPerPixel / 8.0)
            $sampleBytes = if ($depth -eq 16) { 2 } else { 1 }
            $sampleMask = (1 -shl $depth) - 1
            # Each pass is an x/y origin followed by an x/y stride.
            $passes = ,@(0, 0, 1, 1)
            if ($interlace -eq 1) {
                $passes = @(
                    @(0, 0, 8, 8), @(4, 0, 8, 8), @(0, 4, 4, 8), @(2, 0, 4, 4),
                    @(0, 2, 2, 4), @(1, 0, 2, 2), @(0, 1, 1, 2)
                )
            }
            foreach ($pass in $passes) {
                $startX, $startY, $stepX, $stepY = $pass
                if ($startX -ge $width -or $startY -ge $height) { continue }
                $passWidth = [int][math]::Ceiling(($width - $startX) / $stepX)
                $rowLength = [int][math]::Ceiling(([long]$passWidth * $bitsPerPixel) / 8.0)
                $previous = [byte[]]::new($rowLength)
                for ($y = $startY; $y -lt $height; $y += $stepY) {
                    $filter = $scanlines.ReadByte()
                    $row = $scanlines.ReadBytes($rowLength)
                    if ($filter -gt 4 -or $row.Length -ne $rowLength) {
                        throw "Invalid PNG scanline in '$Path'."
                    }
                    if ($filter -ne 0) {
                        for ($i = 0; $i -lt $rowLength; $i++) {
                            $left = $aboveLeft = 0
                            if ($i -ge $filterStride) {
                                $left = [int]$row[$i - $filterStride]
                                $aboveLeft = [int]$previous[$i - $filterStride]
                            }
                            $above = [int]$previous[$i]
                            $predictor = switch ($filter) {
                                1 { $left }
                                2 { $above }
                                3 { ($left + $above) -shr 1 }
                                4 {
                                    $estimate = $left + $above - $aboveLeft
                                    $dLeft = [math]::Abs($estimate - $left)
                                    $dAbove = [math]::Abs($estimate - $above)
                                    $dCorner = [math]::Abs($estimate - $aboveLeft)
                                    if ($dLeft -le $dAbove -and $dLeft -le $dCorner) { $left }
                                    elseif ($dAbove -le $dCorner) { $above }
                                    else { $aboveLeft }
                                }
                            }
                            $row[$i] = ([int]$row[$i] + $predictor) -band 255
                        }
                    }

                    $sample = 0
                    for ($x = $startX; $x -lt $width; $x += $stepX) {
                        $target = ($y * $width + $x) * 3
                        $bitOffset = [long]$sample * $bitsPerPixel
                        $source = [int]($bitOffset -shr 3)
                        $value = [int]$row[$source]
                        if ($depth -lt 8) {
                            $shift = 8 - $depth - ($bitOffset -band 7)
                            $value = ($value -shr $shift) -band $sampleMask
                        }
                        if ($colorType -eq 3) {
                            $index = 3 * $value
                            if ($index + 2 -ge $palette.Length) { throw "Invalid PNG palette index in '$Path'." }
                            $pixels[$target] = $palette[$index]
                            $pixels[$target + 1] = $palette[$index + 1]
                            $pixels[$target + 2] = $palette[$index + 2]
                        } elseif ($channels -ge 3) {
                            $pixels[$target] = $value
                            $pixels[$target + 1] = $row[$source + $sampleBytes]
                            $pixels[$target + 2] = $row[$source + 2 * $sampleBytes]
                        } else {
                            if ($depth -lt 8) { $value = [int]($value * 255 / $sampleMask) }
                            $pixels[$target] = $value
                            $pixels[$target + 1] = $value
                            $pixels[$target + 2] = $value
                        }
                        $sample++
                    }
                    $previous = $row
                }
            }
        } finally {
            $scanlines.Dispose()
        }
        [pscustomobject]@{ Width = $width; Height = $height; Pixels = $pixels }
    } finally {
        $compressed.Dispose()
        $reader.Dispose()
    }
}

function Read-IUKBmpPixels {
    param([string]$Path)

    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.ReadUInt16() -ne 0x4D42) { throw "Invalid BMP signature in '$Path'." }
        $reader.BaseStream.Position = 10
        $offset = $reader.ReadUInt32()
        $headerSize = $reader.ReadUInt32()
        if ($headerSize -lt 40 -or $offset -lt (14L + $headerSize)) {
            throw "Unsupported BMP header in '$Path'."
        }
        $width = $reader.ReadInt32()
        $signedHeight = $reader.ReadInt32()
        $height = [math]::Abs([long]$signedHeight)
        $planes = $reader.ReadUInt16()
        $depth = $reader.ReadUInt16()
        $compression = $reader.ReadUInt32()
        $pixelCount = [long]$width * $height
        if ($width -le 0 -or $height -eq 0 -or $pixelCount * 3.0 -gt [int]::MaxValue -or
            $planes -ne 1 -or $depth -notin 24, 32 -or $compression -ne 0) {
            throw "The portable BMP decoder requires an uncompressed 24-bit or 32-bit image. File '$Path'."
        }
        $bytesPerPixel = $depth -shr 3
        $stride = ([long]$width * $bytesPerPixel + 3L) -band -4L
        if ($stride -gt [int]::MaxValue -or $offset + $stride * $height -gt $reader.BaseStream.Length) {
            throw "Invalid BMP pixel data in '$Path'."
        }

        $pixels = [byte[]]::new([int]($pixelCount * 3))
        $reader.BaseStream.Position = $offset
        for ($y = 0; $y -lt $height; $y++) {
            $row = $reader.ReadBytes([int]$stride)
            $targetY = if ($signedHeight -lt 0) { $y } else { $height - 1 - $y }
            $target = $targetY * $width * 3
            for ($x = 0; $x -lt $width; $x++) {
                $source = $x * $bytesPerPixel
                $pixels[$target] = $row[$source + 2]
                $pixels[$target + 1] = $row[$source + 1]
                $pixels[$target + 2] = $row[$source]
                $target += 3
            }
        }
        [pscustomobject]@{ Width = $width; Height = [int]$height; Pixels = $pixels }
    } finally {
        $reader.Dispose()
    }
}

function Read-IUKQualityPixels {
    param([string]$Path)

    if ($script:IUKQualityDrawingAvailable) {
        try {
            $bitmap = [System.Drawing.Bitmap]::new($Path)
            try {
                $pixels = [byte[]]::new(3 * $bitmap.Width * $bitmap.Height)
                $index = 0
                for ($y = 0; $y -lt $bitmap.Height; $y++) {
                    for ($x = 0; $x -lt $bitmap.Width; $x++) {
                        $color = $bitmap.GetPixel($x, $y)
                        $pixels[$index] = $color.R
                        $pixels[$index + 1] = $color.G
                        $pixels[$index + 2] = $color.B
                        $index += 3
                    }
                }
                return [pscustomobject]@{ Width = $bitmap.Width; Height = $bitmap.Height; Pixels = $pixels }
            } finally {
                $bitmap.Dispose()
            }
        } catch {
            Write-Verbose "System.Drawing could not read '$Path'. $($_.Exception.Message)"
        }
    }

    switch ([IO.Path]::GetExtension($Path)) {
        '.png' { Read-IUKPngPixels -Path $Path }
        '.bmp' { Read-IUKBmpPixels -Path $Path }
        default { throw "No decoder could read '$Path'. The portable decoder supports PNG and uncompressed 24-bit or 32-bit BMP." }
    }
}

function Measure-IUKQualityPixels {
    param([object]$Reference, [object]$Test)

    $exact = $Reference.Width -eq $Test.Width -and $Reference.Height -eq $Test.Height
    $width = $Reference.Width
    $height = $Reference.Height
    $count = [double]$width * $height
    $scaleX = $Test.Width / $width
    $scaleY = $Test.Height / $height
    $referencePixels = $Reference.Pixels
    $testPixels = $Test.Pixels
    $sumSqRgb = $sumSqY = $sumAbsY = 0.0
    $sumRefY = $sumTestY = $sumRefSq = $sumTestSq = $sumProduct = 0.0

    for ($y = 0; $y -lt $height; $y++) {
        $sourceY = [math]::Clamp(($y + 0.5) * $scaleY - 0.5, 0.0, [double]($Test.Height - 1))
        $topY = [int][math]::Floor($sourceY)
        $topRow = 3 * $Test.Width * $topY
        $bottomRow = 3 * $Test.Width * [math]::Min($topY + 1, $Test.Height - 1)
        $weightY = $sourceY - $topY
        for ($x = 0; $x -lt $width; $x++) {
            $index = 3 * ($y * $width + $x)
            $r1 = [double]$referencePixels[$index]
            $g1 = [double]$referencePixels[$index + 1]
            $b1 = [double]$referencePixels[$index + 2]
            if ($exact) {
                $r2 = [double]$testPixels[$index]
                $g2 = [double]$testPixels[$index + 1]
                $b2 = [double]$testPixels[$index + 2]
            } else {
                $sourceX = [math]::Clamp(($x + 0.5) * $scaleX - 0.5, 0.0, [double]($Test.Width - 1))
                $leftX = [int][math]::Floor($sourceX)
                $left = 3 * $leftX
                $right = 3 * [math]::Min($leftX + 1, $Test.Width - 1)
                $weightX = $sourceX - $leftX
                $rgb = for ($channel = 0; $channel -lt 3; $channel++) {
                    $top = (1 - $weightX) * $testPixels[$topRow + $left + $channel] +
                        $weightX * $testPixels[$topRow + $right + $channel]
                    $bottom = (1 - $weightX) * $testPixels[$bottomRow + $left + $channel] +
                        $weightX * $testPixels[$bottomRow + $right + $channel]
                    (1 - $weightY) * $top + $weightY * $bottom
                }
                $r2, $g2, $b2 = $rgb
            }

            $dr = $r1 - $r2
            $dg = $g1 - $g2
            $db = $b1 - $b2
            $sumSqRgb += $dr * $dr + $dg * $dg + $db * $db
            $refY = 0.299 * $r1 + 0.587 * $g1 + 0.114 * $b1
            $testY = 0.299 * $r2 + 0.587 * $g2 + 0.114 * $b2
            $deltaY = $refY - $testY
            $sumSqY += $deltaY * $deltaY
            $sumAbsY += [math]::Abs($deltaY)
            $sumRefY += $refY
            $sumTestY += $testY
            $sumRefSq += $refY * $refY
            $sumTestSq += $testY * $testY
            $sumProduct += $refY * $testY
        }
    }

    # Use one SSIM window over the image for the PowerShell fallback.
    $meanRef = $sumRefY / $count
    $meanTest = $sumTestY / $count
    $varRef = [math]::Max(0.0, $sumRefSq / $count - $meanRef * $meanRef)
    $varTest = [math]::Max(0.0, $sumTestSq / $count - $meanTest * $meanTest)
    $covariance = $sumProduct / $count - $meanRef * $meanTest
    $ssim = ((2 * $meanRef * $meanTest + 6.5025) * (2 * $covariance + 58.5225)) /
        (($meanRef * $meanRef + $meanTest * $meanTest + 6.5025) * ($varRef + $varTest + 58.5225))

    [pscustomobject]@{
        PsnrY = if ($sumSqY -eq 0) { [double]::PositiveInfinity } else { 10 * [math]::Log10(65025.0 * $count / $sumSqY) }
        PsnrRgb = if ($sumSqRgb -eq 0) { [double]::PositiveInfinity } else { 10 * [math]::Log10(65025.0 * 3 * $count / $sumSqRgb) }
        SsimY = if ($sumSqY -eq 0) { 1.0 } else { [math]::Clamp($ssim, -1.0, 1.0) }
        MaeY = $sumAbsY / $count
        RefWidth = $width
        RefHeight = $height
        TestWidth = $Test.Width
        TestHeight = $Test.Height
        ExactSizeMatch = $exact
        AlignmentPolicy = if ($exact) { 'exact' } else { 'bilinear_aligned_to_hr' }
        SsimMethod = 'global'
    }
}

function Measure-IUKImagePairQuality {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReferencePath,
        [Parameter(Mandatory)][string]$UpscaledPath
    )

    $referenceFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReferencePath)
    $upscaledFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($UpscaledPath)
    Initialize-IUKQualityMetrics
    if ($null -ne ('ImageUpscaleKit.Metrics.ImageMetricsCalculator' -as [type])) {
        try {
            $result = [ImageUpscaleKit.Metrics.ImageMetricsCalculator]::CompareFiles($referenceFile, $upscaledFile)
            return [pscustomobject]@{
                PsnrY = $result.PsnrY
                PsnrRgb = $result.PsnrRgb
                SsimY = $result.SsimY
                MaeY = $null
                RefWidth = $result.RefWidth
                RefHeight = $result.RefHeight
                TestWidth = $result.TestWidth
                TestHeight = $result.TestHeight
                ExactSizeMatch = $result.ExactSizeMatch
                AlignmentPolicy = $result.AlignmentPolicy
                SsimMethod = 'gaussian_window'
            }
        } catch {
            Write-Verbose "The C# calculator could not compare this pair. $($_.Exception.Message)"
        }
    }

    $referencePixels = Read-IUKQualityPixels -Path $referenceFile
    $upscaledPixels = Read-IUKQualityPixels -Path $upscaledFile
    Measure-IUKQualityPixels -Reference $referencePixels -Test $upscaledPixels
}

function Invoke-IUKQualityEvaluation {
    param(
        [Parameter(Mandatory)][string]$ReferenceDir,
        [Parameter(Mandatory)][string]$UpscaledDir,
        [double]$MinPsnrY = 28.0,
        [double]$MinSsimY = 0.85
    )

    $images = Find-IUKImagePairs -ReferenceDir $ReferenceDir -UpscaledDir $UpscaledDir
    $outlierCount = $failedCount = 0
    $sumPsnrY = $sumPsnrRgb = $sumSsimY = $sumMaeY = 0.0
    $maeCount = 0
    $results = @(foreach ($pair in $images.Pairs) {
        $row = [pscustomobject]@{
            Stem = $pair.Stem
            ReferencePath = $pair.ReferencePath
            UpscaledPath = $pair.UpscaledPath
            PsnrY = $null
            PsnrRgb = $null
            SsimY = $null
            MaeY = $null
            RefWidth = $null
            RefHeight = $null
            TestWidth = $null
            TestHeight = $null
            ExactSizeMatch = $null
            AlignmentPolicy = $null
            SsimMethod = $null
            BelowThreshold = $false
            Error = $null
        }
        try {
            $r = Measure-IUKImagePairQuality -ReferencePath $pair.ReferencePath -UpscaledPath $pair.UpscaledPath -ErrorAction Stop
            foreach ($field in 'PsnrY', 'PsnrRgb', 'SsimY', 'MaeY', 'RefWidth', 'RefHeight',
                'TestWidth', 'TestHeight', 'ExactSizeMatch', 'AlignmentPolicy', 'SsimMethod') {
                $row.$field = $r.$field
            }
            $row.BelowThreshold = $r.PsnrY -lt $MinPsnrY -or $r.SsimY -lt $MinSsimY
            if ($row.BelowThreshold) { $outlierCount++ }
            $sumPsnrY += $r.PsnrY
            $sumPsnrRgb += $r.PsnrRgb
            $sumSsimY += $r.SsimY
            if ($null -ne $r.MaeY) {
                $sumMaeY += $r.MaeY
                $maeCount++
            }
        } catch {
            $row.Error = $_.Exception.Message
            $failedCount++
        }
        $row
    })

    $measuredCount = $results.Count - $failedCount
    [pscustomobject]@{
        ReferenceDir = $ReferenceDir
        UpscaledDir = $UpscaledDir
        MinPsnrY = $MinPsnrY
        MinSsimY = $MinSsimY
        PairCount = $results.Count
        MeasuredCount = $measuredCount
        OutlierCount = $outlierCount
        FailedCount = $failedCount
        AvgPsnrY = if ($measuredCount -gt 0) { $sumPsnrY / $measuredCount } else { $null }
        AvgPsnrRgb = if ($measuredCount -gt 0) { $sumPsnrRgb / $measuredCount } else { $null }
        AvgSsimY = if ($measuredCount -gt 0) { $sumSsimY / $measuredCount } else { $null }
        AvgMaeY = if ($maeCount -gt 0) { $sumMaeY / $maeCount } else { $null }
        UnmatchedReference = $images.UnmatchedReference
        UnmatchedUpscaled = $images.UnmatchedUpscaled
        Results = $results
    }
}

function Format-IUKQualityNumber {
    param($Value, [string]$Format)

    if ($null -eq $Value) { return 'N/A' }
    ([double]$Value).ToString($Format, [Globalization.CultureInfo]::InvariantCulture)
}

function Format-IUKQualityMarkdown {
    param([Parameter(Mandatory)][object]$Evaluation)

    $lines = @(
        '# Image Quality Evaluation'
        ''
        "**Pairs** $($Evaluation.PairCount) · **Outliers** $($Evaluation.OutlierCount) · **Failed** $($Evaluation.FailedCount) · **Unmatched references** $($Evaluation.UnmatchedReference.Count) · **Unmatched upscaled** $($Evaluation.UnmatchedUpscaled.Count)"
        ''
        "Averages are $(Format-IUKQualityNumber $Evaluation.AvgPsnrY '0.00') dB PSNR Y, $(Format-IUKQualityNumber $Evaluation.AvgPsnrRgb '0.00') dB PSNR RGB, and $(Format-IUKQualityNumber $Evaluation.AvgSsimY '0.0000') SSIM Y."
        ''
        '| Upscaled image | PSNR Y (dB) | PSNR RGB (dB) | SSIM Y | Result |'
        '| --- | ---: | ---: | ---: | --- |'
        foreach ($row in $Evaluation.Results) {
            $name = [IO.Path]::GetFileName($row.UpscaledPath).Replace('\', '\\').Replace('|', '\|') -replace '[\r\n]+', ' '
            $status = if ($null -ne $row.Error) { 'Failed' } elseif ($row.BelowThreshold) { 'Below threshold' } else { 'Pass' }
            "| $name | $(Format-IUKQualityNumber $row.PsnrY '0.00') | $(Format-IUKQualityNumber $row.PsnrRgb '0.00') | $(Format-IUKQualityNumber $row.SsimY '0.0000') | $status |"
        }
    )
    $lines -join [Environment]::NewLine
}

function Export-IUKQualityCsv {
    param(
        [Parameter(Mandatory)][object]$Evaluation,
        [Parameter(Mandatory)][string]$Path
    )

    if ($Evaluation.Results.Count -gt 0) {
        $Evaluation.Results | Export-Csv -LiteralPath $Path -Encoding utf8 -ErrorAction Stop
    } else {
        $header = '"Stem","ReferencePath","UpscaledPath","PsnrY","PsnrRgb","SsimY","MaeY","RefWidth","RefHeight","TestWidth","TestHeight","ExactSizeMatch","AlignmentPolicy","SsimMethod","BelowThreshold","Error"'
        Set-Content -LiteralPath $Path -Value $header -Encoding utf8 -ErrorAction Stop
    }
}
