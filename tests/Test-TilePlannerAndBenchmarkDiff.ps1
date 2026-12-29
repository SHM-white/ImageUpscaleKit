#Requires -Version 7.0

$ErrorActionPreference = 'Stop'

function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "Assertion failed. $Message" }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'src/TilePlanner.ps1')
. (Join-Path $repoRoot 'src/BenchmarkDiff.ps1')

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('iuk-planner-diff-' + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($tempDir)

try {
    # These fixtures contain the headers needed to read dimensions.
    $pngBytes = [byte[]]@(
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A
        0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52
        0, 0, 0x07, 0x80, 0, 0, 0x04, 0x38
        8, 2, 0, 0, 0, 0x67, 0xB1, 0x56, 0x14
        0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
    )
    $bmpBytes = [byte[]]@(
        0x42, 0x4D, 54, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0
        40, 0, 0, 0, 0x80, 0x02, 0, 0, 0x20, 0xFE, 0xFF, 0xFF
        1, 0, 24, 0 # Planes and bits per pixel
        0, 0, 0, 0, 0, 0, 0, 0 # Compression and image size
        0, 0, 0, 0, 0, 0, 0, 0 # Horizontal and vertical resolution
        0, 0, 0, 0, 0, 0, 0, 0 # Color table fields
    )
    $jpegBytes = [byte[]]@(
        0xFF, 0xD8
        0xFF, 0xE1, 0, 4, 0x12, 0x34 # APP1 segment
        0xFF, 0xFF, 0xC0, 0, 11, 8, 0x02, 0xD0, 0x05, 0, 1, 1, 0x11, 0
        0xFF, 0xD9
    )
    $webpBytes = [byte[]]@(
        0x52, 0x49, 0x46, 0x46, 18, 0, 0, 0, 0x57, 0x45, 0x42, 0x50
        0x56, 0x50, 0x38, 0x4C, 5, 0, 0, 0, 0x2F, 0xFF, 0xC1, 0x3F, 0, 0
    )

    $fixtures = @(
        @{ File = 'sample.png'; Bytes = $pngBytes; Format = 'PNG'; Width = 1920; Height = 1080 }
        @{ File = 'sample.bmp'; Bytes = $bmpBytes; Format = 'BMP'; Width = 640; Height = 480 }
        @{ File = 'sample.jpg'; Bytes = $jpegBytes; Format = 'JPEG'; Width = 1280; Height = 720 }
        @{ File = 'sample.webp'; Bytes = $webpBytes; Format = 'WebP'; Width = 512; Height = 256 }
    )
    foreach ($fixture in $fixtures) {
        $path = Join-Path $tempDir $fixture.File
        [System.IO.File]::WriteAllBytes($path, $fixture.Bytes)
        $image = Get-IUKImageDimensions -Path $path
        Assert ($image.Format -ceq $fixture.Format) "Expected $($fixture.Format) for $path."
        Assert ($image.Width -eq $fixture.Width -and $image.Height -eq $fixture.Height) "Unexpected dimensions for $path."
    }

    $pngPath = Join-Path $tempDir 'sample.png'
    $truncatedPath = Join-Path $tempDir 'truncated.png'
    $unsupportedPath = Join-Path $tempDir 'unsupported.dat'
    $missingPath = Join-Path $tempDir 'missing.png'
    [System.IO.File]::WriteAllBytes($truncatedPath, [byte[]]$pngBytes[0..22])
    [System.IO.File]::WriteAllBytes($unsupportedPath, [byte[]]@(1, 2, 3, 4, 5, 6, 7, 8))
    foreach ($invalid in @(
        @{ Path = $truncatedPath; Pattern = 'Truncated PNG' }
        @{ Path = $unsupportedPath; Pattern = 'Unsupported image format' }
        @{ Path = $missingPath; Pattern = 'Cannot read image dimensions' }
    )) {
        $errorMessage = $null
        try { $null = Get-IUKImageDimensions -Path $invalid.Path } catch { $errorMessage = $_.Exception.Message }
        Assert ($errorMessage -match $invalid.Pattern) "Expected a clear error for $($invalid.Path)."
    }

    $small = Get-IUKUpscalePlan -Width 640 -Height 480 -Engine ncnn -Scale 2 -VramGb 24
    Assert ($small.RecommendedTile -eq 0 -and -not $small.NeedsTiling) 'Expected the small image to fit untiled.'
    Assert ($small.OutputWidth -eq 1280 -and $small.OutputHeight -eq 960) 'Unexpected scaled dimensions.'
    $large = Get-IUKUpscalePlan -Width 7680 -Height 4320 -Engine ncnn -Scale 4 -VramGb 4 -Precision fp32
    Assert ($large.RecommendedTile -gt 0 -and $large.NeedsTiling) 'Expected the 8K image to require tiling.'
    Assert ($large.RecommendedBatchSize -in (1..8)) 'Expected a batch size from 1 through 8.'

    $batch = Get-IUKBatchUpscalePlan -Paths $pngPath, $truncatedPath -Engine ncnn -Scale 2 -VramGb 24
    Assert ($batch.FailedCount -eq 1 -and $batch.Items[0].Ok -and -not $batch.Items[1].Ok) 'Expected one per-file failure.'
    Assert ($batch.WorstCaseTile -eq 0 -and $batch.SafeBatchSize -eq $batch.Items[0].Plan.RecommendedBatchSize) 'Unexpected batch recommendations.'

    $cliPath = Join-Path $repoRoot 'Plan-Upscale.ps1'
    $cliJson = & pwsh -NoProfile -NonInteractive -File $cliPath -Path $pngPath -Json
    Assert ($LASTEXITCODE -eq 0) 'Expected Plan-Upscale.ps1 to exit successfully.'
    $cliPlan = ($cliJson -join "`n") | ConvertFrom-Json
    Assert ($cliPlan.FailedCount -eq 0 -and $cliPlan.Items.Count -eq 1 -and $cliPlan.Items[0].Ok) 'Unexpected CLI JSON summary.'
    Assert ($cliPlan.Items[0].Plan.OutputWidth -eq 3840) 'Unexpected CLI output width.'

    $baseline = @(
        [pscustomobject]@{ Backend = 'fast'; Scale = 2; WarmAvgMs = 100; MegapixelsPerSec = 20; AvgPsnrY = 32 }
        [pscustomobject]@{ Name = 'steady'; Scale = 3; WarmAvgMs = 100; MegapixelsPerSec = 'N/A'; AvgPsnrY = 32 }
        [pscustomobject]@{ Backend = 'slow'; Scale = 2; WarmAvgMs = 100; MegapixelsPerSec = 20; AvgPsnrY = 32 }
        [pscustomobject]@{ Backend = '<script>alert(1)</script>'; Scale = 2; WarmAvgMs = 100; AvgPsnrY = 32 }
        [pscustomobject]@{ Backend = 'fast'; Scale = 3; WarmAvgMs = 100 }
    )
    $candidate = @(
        [pscustomobject]@{ Engine = 'FAST'; Scale = '2'; WarmAvgMs = '75'; MegapixelsPerSec = '25'; AvgPsnrY = '32' }
        [pscustomobject]@{ Case = 'steady'; Scale = 3; WarmAvgMs = 110; MegapixelsPerSec = 20; AvgPsnrY = 31.8 }
        [pscustomobject]@{ Backend = 'slow'; Scale = 2; WarmAvgMs = 120; MegapixelsPerSec = 18; AvgPsnrY = 32 }
        [pscustomobject]@{ Backend = '<script>alert(1)</script>'; Scale = 2; WarmAvgMs = 80; AvgPsnrY = 31.5 }
        [pscustomobject]@{ Backend = 'candidate|only'; Scale = 4; WarmAvgMs = 100 }
    )
    $diff = Compare-IUKBenchmarkRuns -BaselineRows $baseline -CandidateRows $candidate
    Assert ($diff.Matched.Count -eq 4) 'Expected four matched rows.'
    Assert ($diff.Matched[0].Status -eq 'improved' -and $diff.ImprovedCount -eq 1) 'Expected one improved row.'
    Assert ($diff.Matched[0].WarmAvgMsDelta -eq -25 -and $diff.Matched[0].WarmAvgMsDeltaPct -eq -25) 'Unexpected latency delta.'
    Assert ([math]::Abs($diff.Matched[0].Speedup - (4.0 / 3)) -lt 0.000001) 'Unexpected speedup.'
    Assert ($diff.Matched[0].MegapixelsPerSecDelta -eq 5) 'Unexpected throughput delta.'
    Assert ($diff.Matched[1].Status -eq 'unchanged' -and $null -eq $diff.Matched[1].MegapixelsPerSecDelta) 'Expected changes at the tolerances to be unchanged.'
    Assert ($diff.Matched[2].Status -eq 'regressed') 'Expected a latency regression.'
    Assert ($diff.Matched[3].Status -eq 'regressed' -and $diff.Matched[3].AvgPsnrYDelta -eq -0.5) 'Expected a PSNR regression despite faster latency.'
    Assert ($diff.HasRegression -and $diff.RegressedCount -eq 2) 'Unexpected regression summary.'
    Assert ($diff.OnlyInBaseline.Count -eq 1 -and $diff.OnlyInBaseline[0].Scale -eq 3) 'Expected the baseline-only scale to be listed.'
    Assert ($diff.OnlyInCandidate.Count -eq 1 -and $diff.OnlyInCandidate[0].Backend -eq 'candidate|only') 'Expected the candidate-only backend to be listed.'

    $markdown = Format-IUKBenchmarkDiffMarkdown -Diff $diff
    Assert ($markdown.Contains('| Backend | Scale |') -and $markdown.Contains('| --- | --- |')) 'Expected a Markdown table.'
    Assert ($markdown.Contains('Only in baseline') -and $markdown.Contains('candidate\|only')) 'Expected unmatched rows and escaped pipes in Markdown.'
    $html = Format-IUKBenchmarkDiffHtml -Diff $diff
    Assert ($html.Contains('<table>') -and $html.Contains('regressed')) 'Expected an HTML comparison table.'
    Assert ($html.Contains('&lt;script&gt;alert(1)&lt;/script&gt;') -and -not $html.Contains('<script>')) 'Expected the script tag to be HTML-encoded.'

    $csvPath = Join-Path $tempDir 'baseline.csv'
    $jsonPath = Join-Path $tempDir 'candidate.json'
    $baseline[0] | Export-Csv -LiteralPath $csvPath -NoTypeInformation
    ConvertTo-Json -InputObject $candidate | Set-Content -LiteralPath $jsonPath
    $csvRows = @(Import-IUKBenchmarkRows -Path $csvPath)
    $jsonRows = @(Import-IUKBenchmarkRows -Path $jsonPath)
    Assert ($csvRows.Count -eq 1 -and $csvRows[0].Backend -eq 'fast') 'Expected one imported CSV row.'
    Assert ($jsonRows.Count -eq $candidate.Count -and $jsonRows[0].Engine -eq 'FAST') 'Expected the imported JSON rows.'

    Write-Output 'PASS: TilePlanner, Plan-Upscale CLI, and BenchmarkDiff tests.'
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force
}
