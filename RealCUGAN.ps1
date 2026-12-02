param(
    [Parameter(Mandatory = $true)] [string]$InputPath,
    [string]$OutputPath,
    [ValidateSet('models-se', 'models-pro', 'models-nose')] [string]$Model = 'models-se',
    [ValidateSet('2', '3', '4')] [string]$Scale = '2',
    [ValidateSet(-1, 0, 1, 2, 3)] [int]$NoiseLevel = -1,
    [int]$Tile = 0,
    [ValidateRange(0, 3)] [int]$SyncGap = 3,
    [string]$Gpu = 'auto',
    [string]$Threads = '1:2:2',
    [ValidateSet('png', 'jpg', 'webp')] [string]$Format = 'png',
    [switch]$Tta,
    [switch]$VerboseLog,
    [string]$LogPath,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $root 'ConfigHelpers.ps1')
$rcDir = Join-Path $root 'bin\realcugan'
$exe = Join-Path $rcDir 'realcugan-ncnn-vulkan.exe'

function Test-IUKRealCuganCombination([string]$M, [string]$S, [int]$N) {
    if ($M -eq 'models-nose') {
        if ($S -ne '2' -or $N -ne -1) {
            throw "Real-CUGAN '$M' supports only Scale=2 and NoiseLevel=-1 (no-denoise). Got Scale=$S, NoiseLevel=$N."
        }
        return
    }
    if ($M -eq 'models-pro') {
        if ($S -notin @('2', '3') -or $N -notin @(-1, 0, 3)) {
            throw "Real-CUGAN '$M' supports Scale 2/3 and NoiseLevel -1/0/3. Got Scale=$S, NoiseLevel=$N."
        }
        return
    }
    if ($M -eq 'models-se') {
        if ($S -eq '2') { return }
        if ($S -in @('3', '4') -and $N -in @(-1, 0, 3)) { return }
        throw "Real-CUGAN '$M' at Scale=${S}x supports NoiseLevel -1, 0, or 3 (not $N)."
    }
}

Test-IUKRealCuganCombination -M $Model -S $Scale -N $NoiseLevel
if ($Tile -ne 0 -and $Tile -lt 32) { throw 'Real-CUGAN -Tile must be 0 or at least 32.' }
if ($Gpu -and $Gpu -ne 'auto' -and $Gpu -notmatch '\A[0-9]+(?:,[0-9]+)*\z') {
    throw 'Real-CUGAN -Gpu must be auto or a comma-separated list of GPU indices.'
}
if ($Threads -and $Threads -notmatch '\A0*[1-9][0-9]*:0*[1-9][0-9]*(?:,0*[1-9][0-9]*)*:0*[1-9][0-9]*\z') {
    throw 'Real-CUGAN -Threads uses load:process:save counts, such as 1:2:2.'
}

$modelDir = Join-Path $rcDir $Model
$supportedExts = @('.png', '.jpg', '.jpeg', '.webp', '.bmp', '.tif', '.tiff')
$nativeExts = @('.png', '.jpg', '.jpeg', '.webp')
$inputs = Get-IUKImageInputs $InputPath $supportedExts -RequireSupportedExtension
$inputItem = $inputs.Item
$Format = $Format.ToLowerInvariant()

if (-not $OutputPath) {
    $OutputPath = if ($inputItem.PSIsContainer) {
        Get-IUKSiblingOutputPath $inputItem "_realcugan_x$Scale"
    } else {
        Join-Path $inputItem.DirectoryName ("{0}_realcugan_x{1}.{2}" -f $inputItem.BaseName, $Scale, $Format)
    }
}
$OutputPath = Resolve-IUKFilePath $OutputPath
$isDirOutput = $inputItem.PSIsContainer -or (Test-Path -LiteralPath $OutputPath -PathType Container)

if ($isDirOutput -and ($inputItem.FullName.TrimEnd('\') -eq $OutputPath.TrimEnd('\') -or
    (Test-Path -LiteralPath $OutputPath -PathType Leaf))) {
    throw "Batch output must be a directory distinct from the input: $OutputPath"
}

$work = Join-Path $root ('temp\realcugan-job-' + [guid]::NewGuid().ToString('N'))
$relDir = '..\..\temp\' + (Split-Path -Leaf $work)
$jobs = @(foreach ($file in $inputs.Files) {
    $dest = if ($isDirOutput) { Join-Path $OutputPath "$($file.BaseName).$Format" } else { $OutputPath }
    if ($dest -eq $file.FullName) { throw "Output must not replace the input image: $dest" }

    # Stage ASCII relative filenames for the native Windows CLI.
    $ext = $file.Extension.ToLowerInvariant()
    $convert = $ext -notin $nativeExts
    $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $stageInName = "in_$id" + $(if ($convert) { '.png' } else { $ext })
    $stageOutName = "out_$id.$Format"
    $cliArgs = @('-i', "$relDir\$stageInName", '-o', "$relDir\$stageOutName", '-m', $Model, '-s', $Scale, '-n', [string]$NoiseLevel, '-t', [string]$Tile, '-c', [string]$SyncGap, '-f', $Format)
    if ($Gpu -and $Gpu -ne 'auto') { $cliArgs += @('-g', $Gpu) }
    if ($Threads) { $cliArgs += @('-j', $Threads) }
    if ($Tta) { $cliArgs += '-x' }
    if ($VerboseLog) { $cliArgs += '-v' }
    [pscustomobject]@{
        input = $file.FullName; output = $dest; arguments = $cliArgs
        stageInput = $stageInName; stageOutput = $stageOutName; convertToPng = $convert
    }
})
Assert-IUKImageDestinations $jobs $inputs.Files
$backendExists = Test-Path -LiteralPath $exe -PathType Leaf
$modelExists = Test-Path -LiteralPath $modelDir -PathType Container
if ($DryRun) {
    Write-IUKDryRunPlan realcugan @((Join-Path $root 'config.json'), $PSCommandPath) $inputItem.FullName $OutputPath $jobs @{
        executable = $exe; workingDirectory = $rcDir; stagingDirectory = $work
        installed = $backendExists; modelDirectory = $modelDir; modelInstalled = $modelExists
    }
    return
}
if (-not $backendExists) { throw "Real-CUGAN is not installed ($exe). Run Setup.cmd -Engine realcugan." }
if (-not $modelExists) { throw "Real-CUGAN model pack not found: $modelDir" }
$logFile = New-IUKRunLog $root 'realcugan' $LogPath

Write-Host "Engine: Real-CUGAN NCNN Vulkan"
Write-Host "Model : $Model | Scale: x$Scale | Noise: $NoiseLevel | SyncGap: $SyncGap"
Write-Host "Log   : $logFile"

$workCreated = $false
$job = $null
try {
    if ($jobs.convertToPng -contains $true) { Add-Type -AssemblyName System.Drawing }
    Initialize-IUKJobDirectory $work
    $workCreated = $true
    foreach ($job in $jobs) {
        $dest = $job.output
        $stageIn = Join-Path $work $job.stageInput
        $stageOut = Join-Path $work $job.stageOutput

        Write-IUKRunLog $logFile 'realcugan' "Processing: $($job.input) -> $dest"
        if (-not $job.convertToPng) {
            Copy-Item -LiteralPath $job.input -Destination $stageIn -Force
        } else {
            $img = [System.Drawing.Image]::FromFile($job.input)
            try { $img.Save($stageIn, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $img.Dispose() }
        }

        Invoke-IUKNativeImageTool $exe $rcDir $job.arguments $logFile 'realcugan'
        Assert-IUKEncodedImage $stageOut
        Publish-IUKImageFile $stageOut $dest
        [IO.File]::Delete($stageIn)
        [IO.File]::Delete($stageOut)
        Write-Host "Saved: $dest" -ForegroundColor Green
    }
} catch {
    $inputDescription = if ($job) { $job.input } else { $inputItem.FullName }
    Write-IUKFailureLog $logFile 'realcugan' $_.Exception.Message
    throw "Real-CUGAN failed for '$inputDescription'. Log: $logFile`n$($_.Exception.Message)"
} finally {
    if ($workCreated) { Remove-IUKJobDirectory $root $work 'realcugan-job' }
}
