#Requires -Version 7.0
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'src/QualityEvaluator.ps1')

if ($null -eq ('System.Drawing.Bitmap' -as [type])) {
    Add-Type -AssemblyName System.Drawing.Common
}

function Assert-IUKQuality {
    param([bool]$Condition, [string]$Message)

    if (-not $Condition) { throw $Message }
}

function New-IUKTestPng {
    param([string]$Path, [switch]$Noisy)

    $bitmap = [System.Drawing.Bitmap]::new(8, 8)
    try {
        $random = [Random]::new(42)
        for ($y = 0; $y -lt $bitmap.Height; $y++) {
            for ($x = 0; $x -lt $bitmap.Width; $x++) {
                $level = 96 + 4 * $x + 2 * $y
                $rgb = if ($Noisy) {
                    [System.Drawing.Color]::FromArgb($random.Next(256), $random.Next(256), $random.Next(256))
                } else {
                    [System.Drawing.Color]::FromArgb($level, $level, $level)
                }
                $bitmap.SetPixel($x, $y, $rgb)
            }
        }
        $stream = [IO.File]::Create($Path)
        try {
            $bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
        } finally {
            $stream.Dispose()
        }
    } finally {
        $bitmap.Dispose()
    }
}

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("iuk-quality-" + [guid]::NewGuid().ToString('N'))
try {
    $referenceDir = Join-Path $tempRoot 'references'
    $upscaledDir = Join-Path $tempRoot 'upscaled images'
    [void][IO.Directory]::CreateDirectory($referenceDir)
    [void][IO.Directory]::CreateDirectory($upscaledDir)

    $referencePath = Join-Path $referenceDir 'Sample.png'
    $upscaledPath = Join-Path $upscaledDir 'sample_COMFY_XPU_X2.png'
    $unmatchedReference = Join-Path $referenceDir 'reference-only.png'
    $unmatchedUpscaled = Join-Path $upscaledDir 'upscaled-only_x4.png'
    New-IUKTestPng -Path $referencePath
    Copy-Item -LiteralPath $referencePath -Destination $upscaledPath
    Copy-Item -LiteralPath $referencePath -Destination $unmatchedReference
    Copy-Item -LiteralPath $referencePath -Destination $unmatchedUpscaled

    foreach ($suffix in '_x2', '_X3', '_x4', '_upscaled', '_comfy_xpu', '_RealESRGAN', '_anime4k', '_realcugan') {
        $name = 'Sample{0}.PNG' -f $suffix
        Assert-IUKQuality ((Get-IUKNormalizedStem -Path $name) -ceq 'Sample') "Could not strip '$suffix'."
    }
    Assert-IUKQuality ((Get-IUKNormalizedStem -Path 'Sample_X2_UPSCALED.webp') -ceq 'Sample') 'Could not strip stacked suffixes.'
    Assert-IUKQuality ((Get-IUKNormalizedStem -Path 'Sample_x2_crop.png') -ceq 'Sample_x2_crop') 'Changed a stem with no trailing suffix.'

    $pairs = Find-IUKImagePairs -ReferenceDir $referenceDir -UpscaledDir $upscaledDir
    Assert-IUKQuality ($pairs.Pairs.Count -eq 1) 'Expected one matched pair.'
    Assert-IUKQuality ($pairs.Pairs[0].ReferencePath -eq $referencePath -and $pairs.Pairs[0].UpscaledPath -eq $upscaledPath) 'Paired the wrong files.'
    Assert-IUKQuality ($pairs.UnmatchedReference.Count -eq 1 -and $pairs.UnmatchedReference[0] -eq $unmatchedReference) 'Incorrect unmatched reference files.'
    Assert-IUKQuality ($pairs.UnmatchedUpscaled.Count -eq 1 -and $pairs.UnmatchedUpscaled[0] -eq $unmatchedUpscaled) 'Incorrect unmatched upscaled files.'

    $identical = Measure-IUKImagePairQuality -ReferencePath $referencePath -UpscaledPath $upscaledPath
    Assert-IUKQuality ($identical.PsnrY -ge 99 -and $identical.PsnrRgb -ge 99) 'Identical pixels should have high PSNR.'
    Assert-IUKQuality ([math]::Abs($identical.SsimY - 1.0) -lt 0.000001) 'Identical pixels should have SSIM of 1.'
    Assert-IUKQuality ($identical.ExactSizeMatch -and $identical.RefWidth -eq 8 -and $identical.RefHeight -eq 8 -and
        $identical.TestWidth -eq 8 -and $identical.TestHeight -eq 8) 'Unexpected dimensions for identical images.'

    $portableReference = Read-IUKPngPixels -Path $referencePath
    Assert-IUKQuality ($portableReference.Pixels[0] -eq 96 -and $portableReference.Pixels[1] -eq 96 -and
        $portableReference.Pixels[2] -eq 96) 'The portable PNG decoder should recover the fixture pixels.'

    $psName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    $pwshPath = Join-Path $PSHOME $psName
    $cliPath = Join-Path $repoRoot 'Evaluate-Quality.ps1'
    $cliArgs = @(
        '-NoLogo', '-NoProfile', '-NonInteractive', '-File', $cliPath,
        '-ReferenceDir', $referenceDir, '-UpscaledDir', $upscaledDir, '-Json', '-Strict'
    )
    $cliCsv = Join-Path $tempRoot 'cli.csv'
    $cliMarkdown = Join-Path $tempRoot 'cli.md'
    $output = & $pwshPath @cliArgs -CsvOut $cliCsv -MdOut $cliMarkdown
    $exitCode = $LASTEXITCODE
    $cliPass = $output -join [Environment]::NewLine | ConvertFrom-Json
    Assert-IUKQuality ($exitCode -eq 0 -and $cliPass.OutlierCount -eq 0 -and $cliPass.FailedCount -eq 0 -and
        $cliPass.PairCount -eq 1) 'Strict CLI should pass for an identical pair.'
    Assert-IUKQuality ((Test-Path -LiteralPath $cliCsv -PathType Leaf) -and
        (Test-Path -LiteralPath $cliMarkdown -PathType Leaf)) 'CLI did not create both requested reports.'

    New-IUKTestPng -Path $upscaledPath -Noisy
    $evaluation = Invoke-IUKQualityEvaluation -ReferenceDir $referenceDir -UpscaledDir $upscaledDir
    $noisy = $evaluation.Results[0]
    Assert-IUKQuality ($evaluation.MeasuredCount -eq 1 -and $evaluation.FailedCount -eq 0 -and
        $evaluation.OutlierCount -eq 1 -and $noisy.BelowThreshold) 'The noisy image should count as an outlier.'
    Assert-IUKQuality ($noisy.PsnrY -lt $identical.PsnrY -and $noisy.PsnrRgb -lt $identical.PsnrRgb -and
        $noisy.SsimY -lt $identical.SsimY) 'Noise should lower PSNR and SSIM.'
    Assert-IUKQuality ($evaluation.AvgPsnrY -eq $noisy.PsnrY -and $evaluation.AvgPsnrRgb -eq $noisy.PsnrRgb -and
        $evaluation.AvgSsimY -eq $noisy.SsimY) 'Incorrect averages for a single measured pair.'

    $portableNoisy = Measure-IUKQualityPixels -Reference $portableReference -Test (Read-IUKPngPixels -Path $upscaledPath)
    Assert-IUKQuality ($portableNoisy.PsnrY -lt $identical.PsnrY -and $portableNoisy.SsimY -lt $identical.SsimY -and
        $portableNoisy.MaeY -gt 0) 'The portable metrics should detect the noisy fixture.'

    $markdown = Format-IUKQualityMarkdown -Evaluation $evaluation
    Assert-IUKQuality ($markdown.Contains('| PSNR Y (dB) |') -and $markdown.Contains('**Outliers** 1') -and
        $markdown.Contains('Below threshold')) 'Markdown should report metrics and the outlier.'

    $csvPath = Join-Path $tempRoot 'quality.csv'
    Export-IUKQualityCsv -Evaluation $evaluation -Path $csvPath
    $csv = @(Import-Csv -LiteralPath $csvPath)
    Assert-IUKQuality ($csv.Count -eq 1 -and $csv[0].BelowThreshold -eq 'True' -and
        $csv[0].UpscaledPath -eq $upscaledPath -and -not [string]::IsNullOrWhiteSpace($csv[0].PsnrY)) 'CSV should contain the measured outlier.'

    $output = & $pwshPath @cliArgs
    $exitCode = $LASTEXITCODE
    $cliOutlier = $output -join [Environment]::NewLine | ConvertFrom-Json
    Assert-IUKQuality ($exitCode -eq 1 -and $cliOutlier.OutlierCount -eq 1 -and
        $cliOutlier.FailedCount -eq 0) 'Strict CLI should fail for a threshold outlier.'

    [IO.File]::WriteAllText($upscaledPath, 'Invalid image data.')
    $output = & $pwshPath @cliArgs
    $exitCode = $LASTEXITCODE
    $cliFailure = $output -join [Environment]::NewLine | ConvertFrom-Json
    Assert-IUKQuality ($exitCode -eq 1 -and $cliFailure.FailedCount -eq 1 -and
        $cliFailure.OutlierCount -eq 0 -and $cliFailure.Results[0].Error) 'Strict CLI should fail for an unreadable pair.'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}

'PASS: QualityEvaluator pairing, metrics, threshold, and CLI tests.'
