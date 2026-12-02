param(
    [Parameter(Mandatory=$true)] [string]$InputPath,
    [string]$OutputPath,
    [string]$Model,
    [ValidateSet('auto','cpu','opencl','cuda')] [string]$Processor,
    [ValidateRange(-1,65535)] [int]$Device = -1,
    [ValidateSet('error','overwrite','rename')] [string]$ExistingOutput,
    [ValidateRange(1,256)] [int]$BatchSize,
    [string]$LogPath,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ConfigHelpers.ps1')
$configPath = Join-Path $PSScriptRoot 'config.json'
$cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
$settings = $cfg.anime4kcpp
$backend = if ($settings.backend_path) { [string]$settings.backend_path } else { 'bin/anime4kcpp/ac_cli.exe' }
$backend = Resolve-IUKFilePath $backend $PSScriptRoot
if (-not $Model) { $Model = if ($settings.model) { [string]$settings.model } else { 'acnet-legacy-gan' } }
if (-not $Processor) { $Processor = if ($settings.processor) { [string]$settings.processor } else { 'auto' } }
if ($Processor -notin @('auto','cpu','opencl','cuda')) { throw "Unsupported processor: $Processor" }
if ($Device -lt 0) { $Device = if ($null -ne $settings.device) { [int]$settings.device } else { 0 } }
if ($Device -lt 0) { throw 'Device must be nonnegative.' }
if (-not $ExistingOutput) { $ExistingOutput = if ($settings.existing_output) { [string]$settings.existing_output } else { 'error' } }
if ($ExistingOutput -notin @('error','overwrite','rename')) { throw "Unsupported existing-output policy: $ExistingOutput" }
if (-not $PSBoundParameters.ContainsKey('BatchSize')) { $BatchSize = if ($null -ne $settings.batch_size) { [int]$settings.batch_size } else { 16 } }
if ($BatchSize -lt 1 -or $BatchSize -gt 256) { throw 'BatchSize must be between 1 and 256.' }
$extensions = @('.png','.jpg','.jpeg','.bmp','.webp','.tif','.tiff')
$inputs = Get-IUKImageInputs $InputPath $extensions -RequireSupportedExtension
$item = $inputs.Item
if (-not $OutputPath) {
    $OutputPath = if ($item.PSIsContainer) { Get-IUKSiblingOutputPath $item '_acnet_x2' } else { Join-Path $item.DirectoryName ($item.BaseName + '_acnet_x2.png') }
}
$OutputPath = Resolve-IUKFilePath $OutputPath
$isDirectory = $item.PSIsContainer -or (Test-Path -LiteralPath $OutputPath -PathType Container)
if ($isDirectory) {
    if ([IO.Path]::GetFullPath($item.FullName).TrimEnd('\') -eq $OutputPath.TrimEnd('\')) { throw 'Input and output directories must differ.' }
    if (Test-Path -LiteralPath $OutputPath -PathType Leaf) { throw "Batch output must be a directory: $OutputPath" }
} elseif ([IO.Path]::GetExtension($OutputPath) -ine '.png') { throw 'Anime4KCPP output must be a PNG file or an existing directory.' }
# Preflight the whole batch before processing, including name collisions and overwrites.
$destinations = @{}
$jobs = @(foreach ($file in $inputs.Files) {
    $dest = if ($isDirectory) { Join-Path $OutputPath ($file.BaseName + '.png') } else { $OutputPath }
    if ($dest -eq $file.FullName) { throw 'Output must not replace the input image.' }
    if ($ExistingOutput -eq 'rename') {
        $basePath = Join-Path (Split-Path -Parent $dest) ([IO.Path]::GetFileNameWithoutExtension($dest))
        $number = 1
        while ($destinations.ContainsKey($dest) -or (Test-Path -LiteralPath $dest)) {
            $dest = "${basePath}_$number.png"
            $number++
        }
    } else {
        if ($destinations.ContainsKey($dest)) { throw "Duplicate output name: $dest. Use rename mode to keep both images." }
        if (Test-Path -LiteralPath $dest -PathType Container) { throw "Output is a directory: $dest" }
        if ($ExistingOutput -eq 'error' -and (Test-Path -LiteralPath $dest)) { throw "Output already exists: $dest. Choose overwrite or rename mode." }
    }
    $destinations[$dest] = $true
    [pscustomobject]@{ input=$file.FullName; output=$dest }
})
Assert-IUKImageDestinations $jobs $inputs.Files
$batches = @(for ($offset = 0; $offset -lt $jobs.Count; $offset += $BatchSize) {
    $last = [Math]::Min($offset + $BatchSize, $jobs.Count) - 1
    $files = @($jobs[$offset..$last])
    $inputsForBatch = @(for ($i = 0; $i -lt $files.Count; $i++) {
        ('in{0:D3}' -f $i) + [IO.Path]::GetExtension($files[$i].input).ToLowerInvariant()
    })
    $outputsForBatch = @(for ($i = 0; $i -lt $files.Count; $i++) { 'out{0:D3}.png' -f $i })
    [pscustomobject]@{
        Files = $files
        StageInputs = $inputsForBatch
        StageOutputs = $outputsForBatch
        Arguments = @('-i') + $inputsForBatch + @('-o') + $outputsForBatch + @('-m',$Model,'-p',$Processor,'-d',[string]$Device,'-f','2','-t','1')
    }
})
$backendExists = Test-Path -LiteralPath $backend -PathType Leaf
if ($DryRun) {
    Write-IUKDryRunPlan anime4kcpp $configPath $item.FullName $OutputPath $jobs @{
        executable = $backend
        installed = $backendExists
        batchSize = $BatchSize
        existingOutput = $ExistingOutput
        workingDirectory = 'temp/acnet-job-<id> (one per batch)'
        batches = $batches
    }
    return
}
if (-not $backendExists) { throw 'Anime4KCPP is not installed. Run Setup.cmd -Engine anime4kcpp.' }
$log = New-IUKRunLog $PSScriptRoot 'acnet' $LogPath
Write-Host "Engine: Anime4KCPP / ACNet`nModel: $Model`nScale: 2x`nProcessor: $Processor / Device: $Device`nLog: $log"
$batchCount = $batches.Count
Write-Host "Batch size: $BatchSize / Batches: $batchCount (one image worker per process)"
$batchNumber = 0
foreach ($batch in $batches) {
    $batchNumber++
    $work = Join-Path $PSScriptRoot ('temp/acnet-job-' + [guid]::NewGuid().ToString('N'))
    $workCreated = $false
    try {
        Initialize-IUKJobDirectory $work
        $workCreated = $true
        # ASCII relative paths work around the native image loader's Unicode limitation.
        for ($i = 0; $i -lt $batch.Files.Count; $i++) {
            Copy-Item -LiteralPath $batch.Files[$i].input -Destination (Join-Path $work $batch.StageInputs[$i])
        }
        $header = "Batch $batchNumber/${batchCount}: $($batch.Files.Count) images"
        Write-Host $header
        Write-IUKRunLog $log 'anime4kcpp' $header
        for ($i = 0; $i -lt $batch.Files.Count; $i++) {
            Write-IUKRunLog $log 'anime4kcpp' "$($batch.StageInputs[$i]) = $($batch.Files[$i].input) -> $($batch.Files[$i].output)"
        }
        Invoke-IUKNativeImageTool $backend $work $batch.Arguments $log 'anime4kcpp'
        # Validate every output before replacing any previous result in this batch.
        for ($i = 0; $i -lt $batch.Files.Count; $i++) {
            $temporaryOutput = Join-Path $work $batch.StageOutputs[$i]
            try { Assert-IUKEncodedImage $temporaryOutput }
            catch { throw "Anime4KCPP output failed for $($batch.Files[$i].input). Batch $batchNumber was not saved. $_" }
        }
        for ($i = 0; $i -lt $batch.Files.Count; $i++) {
            $destination = $batch.Files[$i].output
            Publish-IUKImageFile (Join-Path $work $batch.StageOutputs[$i]) $destination -NoClobber:($ExistingOutput -ne 'overwrite')
            Write-Host "Saved: $destination" -ForegroundColor Green
        }
    } catch {
        Write-IUKFailureLog $log 'anime4kcpp' $_.Exception.Message
        throw "Anime4KCPP batch $batchNumber failed. Log: $log`n$($_.Exception.Message)"
    } finally {
        if ($workCreated) { Remove-IUKJobDirectory $PSScriptRoot $work 'acnet-job' }
    }
}
