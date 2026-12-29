function Read-IUKBigEndianUInt16([System.IO.BinaryReader]$Reader) {
    return ([int]$Reader.ReadByte() -shl 8) + $Reader.ReadByte()
}

function Read-IUKBigEndianUInt32([System.IO.BinaryReader]$Reader) {
    return [uint32]($Reader.ReadByte() * 16777216L + $Reader.ReadByte() * 65536 +
        $Reader.ReadByte() * 256 + $Reader.ReadByte())
}

function Read-IUKJpegDimensions([System.IO.BinaryReader]$Reader) {
    $stream = $Reader.BaseStream
    $stream.Position = 2
    while ($stream.Position -lt $stream.Length) {
        if ($Reader.ReadByte() -ne 0xFF) { throw 'Invalid JPEG marker.' }
        do { $marker = $Reader.ReadByte() } while ($marker -eq 0xFF)

        if ($marker -in 0xD9, 0xDA) { break } # End of image or start of scan
        if ($marker -eq 0x01 -or ($marker -ge 0xD0 -and $marker -le 0xD7)) { continue }
        if ($marker -in 0x00, 0xD8) { throw 'Invalid JPEG marker.' }

        $segmentLength = Read-IUKBigEndianUInt16 $Reader
        if ($segmentLength -lt 2) { throw 'Invalid JPEG segment length.' }
        $segmentEnd = $stream.Position + $segmentLength - 2
        if ($segmentEnd -gt $stream.Length) { throw 'Truncated JPEG segment.' }

        if ($marker -in 0xC0, 0xC1, 0xC2) {
            if ($segmentLength -lt 8) { throw 'Truncated JPEG frame header.' }
            [void]$Reader.ReadByte() # Sample precision
            $height = Read-IUKBigEndianUInt16 $Reader
            $width = Read-IUKBigEndianUInt16 $Reader
            return $width, $height
        }
        $stream.Position = $segmentEnd
    }

    throw 'JPEG has no supported SOF0, SOF1, or SOF2 frame header.'
}

function Read-IUKWebPDimensions([System.IO.BinaryReader]$Reader) {
    $stream = $Reader.BaseStream
    $ascii = [System.Text.Encoding]::ASCII
    $stream.Position = 4
    $riffEnd = 8L + $Reader.ReadUInt32()
    if ($riffEnd -gt $stream.Length -or $riffEnd -lt 12) { throw 'Invalid or truncated WebP RIFF header.' }
    if ($ascii.GetString($Reader.ReadBytes(4)) -cne 'WEBP') { throw 'Unsupported RIFF image format.' }

    while ($stream.Position + 8 -le $riffEnd) {
        $chunk = $ascii.GetString($Reader.ReadBytes(4))
        $size = $Reader.ReadUInt32()
        $chunkEnd = $stream.Position + $size + ($size -band 1)
        if ($chunkEnd -gt $riffEnd) { throw 'Truncated WebP chunk.' }

        switch -CaseSensitive ($chunk) {
            'VP8X' {
                if ($size -lt 10) { throw 'Truncated WebP VP8X header.' }
                [void]$Reader.ReadUInt32() # Flags and reserved fields
                $width = 1 + $Reader.ReadByte() + 256 * $Reader.ReadByte() + 65536 * $Reader.ReadByte()
                $height = 1 + $Reader.ReadByte() + 256 * $Reader.ReadByte() + 65536 * $Reader.ReadByte()
                return $width, $height
            }
            'VP8 ' {
                if ($size -lt 10) { throw 'Truncated WebP VP8 frame header.' }
                $frameTag = $Reader.ReadBytes(3)
                $startCode = [BitConverter]::ToString($Reader.ReadBytes(3))
                if (($frameTag[0] -band 1) -ne 0 -or $startCode -ne '9D-01-2A') {
                    throw 'Invalid WebP VP8 key frame header.'
                }
                $width = $Reader.ReadUInt16() -band 0x3FFF
                $height = $Reader.ReadUInt16() -band 0x3FFF
                return $width, $height
            }
            'VP8L' {
                if ($size -lt 5) { throw 'Truncated WebP VP8L header.' }
                if ($Reader.ReadByte() -ne 0x2F) { throw 'Invalid WebP VP8L signature.' }
                $bits = $Reader.ReadUInt32()
                $width = 1 + ($bits -band 0x3FFF)
                $height = 1 + (($bits -shr 14) -band 0x3FFF)
                return $width, $height
            }
        }
        $stream.Position = $chunkEnd
    }

    throw 'WebP has no supported VP8X, VP8, or VP8L header.'
}

function Get-IUKImageDimensions {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $reader = $null
    try {
        $filePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        $reader = [System.IO.BinaryReader]::new([System.IO.File]::OpenRead($filePath))
        $stream = $reader.BaseStream
        $signature = [BitConverter]::ToString($reader.ReadBytes(8))

        if ($signature -eq '89-50-4E-47-0D-0A-1A-0A') {
            $format = 'PNG'
            $ihdrLength = Read-IUKBigEndianUInt32 $reader
            $chunk = [System.Text.Encoding]::ASCII.GetString($reader.ReadBytes(4))
            if ($ihdrLength -ne 13 -or $chunk -cne 'IHDR') { throw 'Invalid PNG IHDR header.' }
            if ($stream.Length - $stream.Position -lt 17) { throw 'Truncated PNG IHDR chunk.' }
            $width = Read-IUKBigEndianUInt32 $reader
            $height = Read-IUKBigEndianUInt32 $reader
        } elseif ($signature.StartsWith('FF-D8')) {
            $format = 'JPEG'
            $width, $height = Read-IUKJpegDimensions $reader
        } elseif ($signature.StartsWith('42-4D')) {
            $format = 'BMP'
            $stream.Position = 14
            $dibSize = $reader.ReadUInt32()
            if ($dibSize -lt 40) { throw 'Unsupported BMP DIB header. Expected 32-bit dimensions.' }
            if (14L + $dibSize -gt $stream.Length) { throw 'Truncated BMP DIB header.' }
            $width = $reader.ReadInt32()
            $height = [math]::Abs([long]$reader.ReadInt32())
        } elseif ($signature.StartsWith('52-49-46-46')) {
            $format = 'WebP'
            $width, $height = Read-IUKWebPDimensions $reader
        } else {
            throw 'Unsupported image format or truncated signature. Expected PNG, JPEG, BMP, or WebP.'
        }

        if ($width -le 0 -or $height -le 0) { throw "Invalid $format dimensions ($width x $height)." }
        return [pscustomobject]@{
            Path = $Path
            Format = $format
            Width = $width
            Height = $height
            Megapixels = [double]$width * $height / 1000000
        }
    } catch [System.IO.EndOfStreamException] {
        throw "Truncated image header in '$Path'."
    } catch {
        throw "Cannot read image dimensions for '$Path'. $($_.Exception.Message)"
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
    }
}

function Get-IUKUpscalePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateRange('Positive')][int]$Width,
        [Parameter(Mandatory)][ValidateRange('Positive')][int]$Height,
        [Parameter(Mandatory)][ValidateSet('ncnn', 'anime4kcpp', 'realcugan', 'comfyui')][string]$Engine,
        [Parameter(Mandatory)][ValidateSet(2, 3, 4)][int]$Scale,
        [Parameter(Mandatory)]
        [ValidateScript({ [double]::IsFinite($_) -and $_ -gt 0 -and $_ -le ([double]::MaxValue / 1024) })]
        [double]$VramGb,
        [ValidateSet('fp16', 'fp32')][string]$Precision = 'fp16'
    )

    # Model overhead is a heuristic and is shared by the images in a batch.
    $modelMb = @{ ncnn = 256; anime4kcpp = 128; realcugan = 384; comfyui = 1024 }[$Engine]
    $precisionMultiplier = if ($Precision -eq 'fp32') { 1.85 } else { 1.0 }
    $modelMb *= $precisionMultiplier

    $pixelCount = [double]$Width * $Height
    $vramBudgetMb = $VramGb * 1024
    $safeBudgetMb = $vramBudgetMb * 0.78
    # RGB input and scaled output tensors use two bytes per channel at fp16.
    $tensorMbPerPixel = 3 * 2 * (1 + $Scale * $Scale) * $precisionMultiplier / 1MB
    $imageMb = $pixelCount * $tensorMbPerPixel
    $peakMb = $modelMb + $imageMb

    $tile = 0
    if ($peakMb -gt $safeBudgetMb) {
        foreach ($tile in 1024, 768, 512, 384, 256, 192, 128) {
            $tilePixels = [math]::Min($Width, $tile) * [math]::Min($Height, $tile)
            $imageMb = $tilePixels * $tensorMbPerPixel
            if ($modelMb + $imageMb -le $safeBudgetMb) { break }
        }
    }

    $batchSize = 1
    $warning = $null
    if ($modelMb + $imageMb -gt $safeBudgetMb) {
        $warning = 'Even one image at tile 128 exceeds the estimated safe VRAM budget.'
    } else {
        while ($batchSize -lt 8 -and $modelMb + $imageMb * ($batchSize + 1) -le $safeBudgetMb) {
            $batchSize++
        }
    }

    return [pscustomobject]@{
        Engine = $Engine.ToLowerInvariant()
        Scale = $Scale
        Precision = $Precision.ToLowerInvariant()
        Width = $Width
        Height = $Height
        OutputWidth = [long]$Width * $Scale
        OutputHeight = [long]$Height * $Scale
        Megapixels = $pixelCount / 1000000
        VramBudgetMb = $vramBudgetMb
        EstimatedPeakMb = $peakMb
        RecommendedTile = $tile
        RecommendedBatchSize = $batchSize
        NeedsTiling = $tile -gt 0
        Warning = $warning
    }
}

function Get-IUKBatchUpscalePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Paths,
        [Parameter(Mandatory)][ValidateSet('ncnn', 'anime4kcpp', 'realcugan', 'comfyui')][string]$Engine,
        [Parameter(Mandatory)][ValidateSet(2, 3, 4)][int]$Scale,
        [Parameter(Mandatory)]
        [ValidateScript({ [double]::IsFinite($_) -and $_ -gt 0 -and $_ -le ([double]::MaxValue / 1024) })]
        [double]$VramGb,
        [ValidateSet('fp16', 'fp32')][string]$Precision = 'fp16'
    )

    $worstCaseTile = 0
    $safeBatchSize = 8
    $failedCount = 0
    $items = @(foreach ($path in $Paths) {
        $dimensions = $null
        try {
            $dimensions = Get-IUKImageDimensions -Path $path
            $plan = Get-IUKUpscalePlan -Width $dimensions.Width -Height $dimensions.Height `
                -Engine $Engine -Scale $Scale -VramGb $VramGb -Precision $Precision

            if ($plan.NeedsTiling -and ($worstCaseTile -eq 0 -or $plan.RecommendedTile -lt $worstCaseTile)) {
                $worstCaseTile = $plan.RecommendedTile
            }
            $safeBatchSize = [math]::Min($safeBatchSize, $plan.RecommendedBatchSize)
            [pscustomobject]@{ Path = $path; Ok = $true; Dimensions = $dimensions; Plan = $plan; Error = $null }
        } catch {
            $failedCount++
            [pscustomobject]@{ Path = $path; Ok = $false; Dimensions = $dimensions; Plan = $null; Error = $_.Exception.Message }
        }
    })

    if ($failedCount -eq $items.Count) { $safeBatchSize = 0 }
    return [pscustomobject]@{
        Items = $items
        WorstCaseTile = $worstCaseTile
        SafeBatchSize = $safeBatchSize
        FailedCount = $failedCount
    }
}
