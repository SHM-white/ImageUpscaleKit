param(
    [Parameter(Position=0)] [string]$InputPath,
    [string]$OutputPath,
    [ValidateSet('ncnn','magpie','anime4kcpp','comfyui','realcugan')] [string]$Engine,
    [string]$Model,
    [string]$Scale,
    [int]$Tile = -1,
    [string]$Gpu,
    [string]$Threads,
    [string]$Format,
    [switch]$Tta,
    [switch]$NoTta,
    [switch]$VerboseLog,
    [ValidateSet('mode','family','effect')] [string]$MagpieSelectionType,
    [string]$MagpieMode,
    [string]$MagpieFamily,
    [string]$MagpieTier,
    [string]$MagpieEffect,
    [ValidateSet('auto','cpu','opencl','cuda')] [string]$AcProcessor,
    [ValidateRange(-1,65535)] [int]$AcDevice = -1,
    [ValidateSet('error','overwrite','rename')] [string]$ExistingOutput,
    [ValidateRange(1,256)] [int]$AcBatchSize,
    [string]$MagpiePreset,
    [string]$ComfyEndpoint,
    [string]$ComfyInstance,
    [string]$ComfyPreset,
    [string]$ComfyWorkflow,
    [string]$ComfyWorkflowMap,
    [hashtable]$ComfyParams,
    [string]$ComfyParamsJson,
    [string]$ComfyManifestPath,
    [switch]$ContinueOnError,
    [ValidateSet(-1,0,1,2,3)] [int]$NoiseLevel = -1,
    [ValidateRange(0,3)] [int]$SyncGap = 3,
    [string]$LogPath,
    [switch]$DryRun,
    [string]$Preset = '',
    [switch]$AutoTile,
    [ValidateRange('NonNegative')] [double]$VramGB = 0,
    [switch]$ConfigCheck
)

$ErrorActionPreference = 'Stop'
try {
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [Console]::OutputEncoding = $utf8NoBom
    $OutputEncoding = $utf8NoBom
} catch {}
$Root = $PSScriptRoot
. (Join-Path $Root 'ConfigHelpers.ps1')
$ConfigPath = Join-Path $Root 'config.json'
try {
    $Cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($ConfigCheck) {
        . (Join-Path $PSScriptRoot 'src\ConfigValidator.ps1')
        $configValidation = Test-IUKConfigObject -Config $Cfg -BaseDir $PSScriptRoot -CheckFiles
    }
} catch {
    if (-not $ConfigCheck) { throw }
    Write-Host "Config check failed: $($_.Exception.Message)"
    exit 1
}

if ($ConfigCheck) {
    if ($configValidation.Ok) {
        Write-Host 'Config check passed.'
    } else {
        Write-Host 'Config check failed.'
    }
    foreach ($message in $configValidation.Errors) {
        Write-Host "Error: $message"
    }
    foreach ($message in $configValidation.Warnings) {
        Write-Warning $message -WarningAction Continue
    }
    if ($configValidation.Ok) { exit 0 }
    exit 1
}

$presetConfig = $null
if ($Preset) {
    . (Join-Path $Root 'src/PresetProfiles.ps1')
    $presetProfile = Get-IUKPresetByName -StorePath (Join-Path $Root 'presets.json') -Name $Preset
    if (-not $presetProfile) { throw "未知的预设 / Unknown preset '$Preset'." }
    $presetConfig = $presetProfile.Config
    if (-not $PSBoundParameters.ContainsKey('Engine')) { $Engine = [string]$presetConfig.engine }
}
if (-not $Engine) { $Engine = [string]$Cfg.engine }

if ($Engine -notin 'ncnn','magpie','anime4kcpp','comfyui','realcugan') {
    throw "无效的引擎 / Invalid engine setting '$Engine' in $ConfigPath. Use ncnn, magpie, anime4kcpp, comfyui or realcugan."
}
$presetEngine = if ($presetConfig) { $presetConfig.$Engine }
if ($presetEngine) {
    if (-not $PSBoundParameters.ContainsKey('Scale')) { $Scale = [string]$presetEngine.scale }
    if (-not $PSBoundParameters.ContainsKey('Model')) { $Model = [string]$presetEngine.model }
}
$parameterGroups = @(
    @{ Names = 'AcProcessor','AcDevice','AcBatchSize','ExistingOutput'; Engines = 'anime4kcpp' }
    @{ Names = 'MagpieSelectionType','MagpieMode','MagpieFamily','MagpieTier','MagpieEffect','MagpiePreset'; Engines = 'magpie' }
    @{ Names = 'ComfyEndpoint','ComfyInstance','ComfyPreset','ComfyWorkflow','ComfyWorkflowMap','ComfyParams','ComfyParamsJson','ComfyManifestPath','ContinueOnError'; Engines = 'comfyui' }
    @{ Names = 'NoiseLevel','SyncGap'; Engines = 'realcugan' }
    @{ Names = 'Tile','Gpu','Threads','Format','Tta','NoTta','VerboseLog'; Engines = 'ncnn','realcugan' }
    @{ Names = 'Model'; Engines = 'ncnn','anime4kcpp','realcugan' }
    @{ Names = 'Scale'; Engines = 'ncnn','anime4kcpp','magpie','realcugan' }
)
foreach ($group in $parameterGroups) {
    if ($Engine -in $group.Engines) { continue }
    foreach ($name in $group.Names) {
        if ($PSBoundParameters.ContainsKey($name)) {
            throw "参数 -$name 仅适用于 / Parameter -$name is supported by $($group.Engines -join ', '); selected engine: $Engine."
        }
    }
}
if (-not $InputPath -and -not ($Engine -eq 'comfyui' -and $ComfyManifestPath)) {
    throw 'InputPath is required unless a ComfyUI manifest is provided.'
}
if ($Tta -and $NoTta) { throw '参数冲突 / Conflicting parameters: choose either -Tta or -NoTta.' }
if ($Tile -lt -1) { throw '无效的分块大小 / Invalid -Tile. Use -1 for the default, 0 for auto, or a positive size.' }
if ($AutoTile -and $Engine -eq 'magpie') {
    throw '-AutoTile 支持 ncnn、anime4kcpp、realcugan 和 comfyui / -AutoTile supports ncnn, anime4kcpp, realcugan and comfyui.'
}

function Write-IUKAutoTileEstimate([int]$PlanningScale) {
    . (Join-Path $Root 'src/TilePlanner.ps1')
    $dimensions = @{ Width = 1920; Height = 1080 }
    if ($InputPath) {
        $source = Get-Item -LiteralPath $InputPath
        if (-not $source.PSIsContainer) {
            $dimensions = Get-IUKImageDimensions -Path $source.FullName
        }
    }
    $budget = if ($VramGB -gt 0) { $VramGB } else { 4 }
    $plan = Get-IUKUpscalePlan -Width $dimensions.Width -Height $dimensions.Height -Engine $Engine -Scale $PlanningScale -VramGb $budget
    Write-Host "AutoTile estimate ($($dimensions.Width)x$($dimensions.Height), ${PlanningScale}x, $budget GB budget)"
    [pscustomobject]$plan | Format-List -Property '*tile*','*peak*','*vram*' | Out-Host
}

if ($Engine -eq 'anime4kcpp') {
    if ($Scale -and $Scale -notin 'auto','2') { throw 'Anime4KCPP 仅支持 2× / Anime4KCPP accepts -Scale 2 or auto.' }
    if ($AutoTile) { Write-IUKAutoTileEstimate 2 }
    $acParams = @{ InputPath=$InputPath; Device=$AcDevice; DryRun=$DryRun }
    if ($OutputPath) { $acParams.OutputPath=$OutputPath }
    if ($LogPath) { $acParams.LogPath=$LogPath }
    if ($Model) { $acParams.Model=$Model }
    if ($AcProcessor) { $acParams.Processor=$AcProcessor }
    if ($ExistingOutput) { $acParams.ExistingOutput=$ExistingOutput }
    if ($PSBoundParameters.ContainsKey('AcBatchSize')) { $acParams.BatchSize=$AcBatchSize }
    & (Join-Path $Root 'Anime4KCPP.ps1') @acParams
    return
}
if ($Engine -eq 'magpie') {
    # PowerShell script calls require a hashtable for named parameter splatting.
    $bridgeParams = @{ InputPath = $InputPath; DryRun = $DryRun }
    if ($OutputPath) { $bridgeParams.OutputPath = $OutputPath }
    if ($LogPath) { $bridgeParams.LogPath = $LogPath }
    if ($Scale) { $bridgeParams.TargetScale = $Scale }
    if ($MagpiePreset) { $bridgeParams.Preset = $MagpiePreset }
    else {
        $requestedSelections = @(
            if ($MagpieMode) { 'mode' }
            if ($MagpieFamily) { 'family' }
            if ($MagpieEffect) { 'effect' }
        )
        if ($requestedSelections.Count -gt 1 -or ($MagpieSelectionType -and $requestedSelections.Count -and $requestedSelections[0] -ne $MagpieSelectionType)) {
            throw 'Magpie 参数冲突 / Choose one of -MagpieMode, -MagpieFamily or -MagpieEffect, matching -MagpieSelectionType.'
        }
        if ($MagpieSelectionType) { $bridgeParams.SelectionType = $MagpieSelectionType }
        elseif ($requestedSelections.Count) { $bridgeParams.SelectionType = $requestedSelections[0] }
        if ($MagpieMode) { $bridgeParams.Mode = $MagpieMode }
        if ($MagpieFamily) { $bridgeParams.Family = $MagpieFamily }
        if ($MagpieTier) { $bridgeParams.Tier = $MagpieTier }
        if ($MagpieEffect) { $bridgeParams.Effect = $MagpieEffect }
    }
    & (Join-Path $Root 'MagpieBridge.ps1') @bridgeParams
    return
}
if ($Engine -eq 'comfyui') {
    $comfyParamsSplat = @{ DryRun = $DryRun }
    if ($InputPath) { $comfyParamsSplat.InputPath = $InputPath }
    if ($ComfyManifestPath) { $comfyParamsSplat.ManifestPath = $ComfyManifestPath }
    if ($ContinueOnError) { $comfyParamsSplat.ContinueOnError = $ContinueOnError }
    if ($OutputPath) { $comfyParamsSplat.OutputPath = $OutputPath }
    if ($LogPath) { $comfyParamsSplat.LogPath = $LogPath }
    if ($ComfyEndpoint) { $comfyParamsSplat.ApiUrl = $ComfyEndpoint }
    if ($ComfyInstance) { $comfyParamsSplat.InstanceName = $ComfyInstance }
    if ($ComfyPreset) { $comfyParamsSplat.PresetName = $ComfyPreset }
    if ($ComfyWorkflow) { $comfyParamsSplat.WorkflowPath = $ComfyWorkflow }
    if ($ComfyWorkflowMap) { $comfyParamsSplat.WorkflowMapPath = $ComfyWorkflowMap }
    $mergedComfyParams = @{}
    if ($ComfyParamsJson) {
        try { $parsedJson = ConvertFrom-Json -InputObject $ComfyParamsJson -AsHashtable -NoEnumerate }
        catch { throw "无效的 JSON / Invalid -ComfyParamsJson: $($_.Exception.Message)" }
        if ($parsedJson -isnot [System.Collections.IDictionary]) { throw '-ComfyParamsJson 必须是 JSON 对象 / must be a JSON object.' }
        foreach ($k in $parsedJson.Keys) { $mergedComfyParams[$k] = $parsedJson[$k] }
    }
    if ($ComfyParams) {
        foreach ($k in $ComfyParams.Keys) { $mergedComfyParams[$k] = $ComfyParams[$k] }
    }
    if ($mergedComfyParams.Count -gt 0) { $comfyParamsSplat.WorkflowParams = $mergedComfyParams }
    if ($AutoTile) {
        $planningScale = if ($mergedComfyParams['scale'] -in 2,3,4) { [int]$mergedComfyParams['scale'] } else { 2 }
        Write-IUKAutoTileEstimate $planningScale
    }
    & (Join-Path $Root 'ComfyUI.ps1') @comfyParamsSplat
    return
}
if ($Engine -eq 'realcugan') {
    if ($AutoTile) {
        $planningScale = if ($Scale -and $Scale -ne 'auto') { $Scale } else { $Cfg.realcugan.scale }
        if ($planningScale -notin 2,3,4) { $planningScale = 2 }
        Write-IUKAutoTileEstimate $planningScale
    }
    $rcParams = @{ InputPath = $InputPath; DryRun = $DryRun }
    if ($OutputPath) { $rcParams.OutputPath = $OutputPath }
    if ($LogPath) { $rcParams.LogPath = $LogPath }
    if ($Model) { $rcParams.Model = $Model }
    if ($Scale -and $Scale -ne 'auto') { $rcParams.Scale = $Scale }
    if ($PSBoundParameters.ContainsKey('NoiseLevel')) { $rcParams.NoiseLevel = $NoiseLevel }
    elseif ($presetEngine -and $null -ne $presetEngine.noise_level) { $rcParams.NoiseLevel = $presetEngine.noise_level }
    if ($Tile -ge 0) { $rcParams.Tile = $Tile }
    if ($PSBoundParameters.ContainsKey('SyncGap')) { $rcParams.SyncGap = $SyncGap }
    if ($Gpu) { $rcParams.Gpu = $Gpu }
    if ($Threads) { $rcParams.Threads = $Threads }
    if ($Format) { $rcParams.Format = $Format }
    if ($Tta) { $rcParams.Tta = $true }
    if ($VerboseLog) { $rcParams.VerboseLog = $true }
    & (Join-Path $Root 'RealCUGAN.ps1') @rcParams
    return
}

$n = $Cfg.ncnn
function Detect-Scale([string]$Name) { if ($Name -match '(?i)(?:^|[^0-9])([234])x') { return $Matches[1] }; if ($Name -match '(?i)x([234])(?:[^0-9]|$)') { return $Matches[1] }; return '4' }

$inputs = Get-IUKImageInputs $InputPath @('.png','.jpg','.jpeg','.webp','.bmp','.gif','.tif','.tiff') -RequireSupportedExtension
$InputItem = $inputs.Item
$InputPath = $InputItem.FullName
$Backend = Resolve-IUKFilePath ([string]$n.backend_path) $Root
$ModelDir = Resolve-IUKFilePath ([string]$n.model_dir) $Root
if (-not $Model) { $Model = [string]$n.model }
if (-not $Model -or $Model.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $Model -in '.','..') {
    throw 'NCNN -Model must be a model name in the configured model directory.'
}
if (-not $Scale) { $Scale = [string]$n.scale }
if (-not $Gpu) { $Gpu = [string]$n.gpu }
if (-not $Threads) { $Threads = [string]$n.threads }
if (-not $Format) { $Format = [string]$n.format }
if ($Tile -lt 0) { $Tile = [int]$n.tile }
if ($Scale -eq 'auto' -or [string]::IsNullOrWhiteSpace($Scale)) { $Scale = Detect-Scale $Model }
if ($Scale -notin '2','3','4') { throw 'NCNN 仅支持 2×、3×、4× / NCNN accepts -Scale auto, 2, 3 or 4.' }
if ($AutoTile) { Write-IUKAutoTileEstimate ([int]$Scale) }
if ($Format -notin 'png','jpg','webp') { throw '无效的输出格式 / Invalid NCNN -Format. Use png, jpg or webp.' }
if ($Tile -ne 0 -and $Tile -lt 32) { throw 'NCNN 分块大小须为 0 或至少 32 / NCNN -Tile must be 0 or at least 32.' }
if ($Gpu -and $Gpu -ne 'auto' -and $Gpu -notmatch '\A[0-9]+(?:,[0-9]+)*\z') {
    throw '无效的 GPU 编号 / NCNN -Gpu must be auto or a comma-separated list of nonnegative GPU indices.'
}
if ($Threads -and $Threads -notmatch '\A0*[1-9][0-9]*:0*[1-9][0-9]*(?:,0*[1-9][0-9]*)*:0*[1-9][0-9]*\z') {
    throw '无效的线程设置 / NCNN -Threads uses load:process:save counts, such as 1:2:2. Use commas for per-GPU process counts.'
}
$Format = $Format.ToLowerInvariant()
if ($Tta) { $UseTta=$true } elseif ($NoTta) { $UseTta=$false } else { $UseTta=[bool]$n.tta }
$UseVerbose = $VerboseLog -or [bool]$n.verbose
$modelFile = if ($Model -eq 'realesr-animevideov3') { "$Model-x$Scale" } else { $Model }
$modelPaths = @((Join-Path $ModelDir ($modelFile+'.param')), (Join-Path $ModelDir ($modelFile+'.bin')))

if (-not $OutputPath) {
    $Suffix=[string]$Cfg.output_suffix
    if ($InputItem.PSIsContainer) { $OutputPath = Get-IUKSiblingOutputPath $InputItem $Suffix }
    else { $OutputPath=Join-Path $InputItem.Directory.FullName ($InputItem.BaseName+$Suffix+'.'+$Format) }
}
$OutputPath = Resolve-IUKFilePath $OutputPath
if (([IO.Path]::TrimEndingDirectorySeparator($InputPath) -eq [IO.Path]::TrimEndingDirectorySeparator($OutputPath)) -or
    ($InputItem.PSIsContainer -and (Test-Path -LiteralPath $OutputPath -PathType Leaf)) -or
    (-not $InputItem.PSIsContainer -and (Test-Path -LiteralPath $OutputPath -PathType Container))) {
    throw "NCNN 要求不同且类型相同的输入与输出路径 / Use distinct paths of the same type (both files or both directories): $OutputPath"
}
if (-not $InputItem.PSIsContainer -and [IO.Path]::GetExtension($OutputPath) -notin '.png','.jpg','.jpeg','.webp') {
    throw 'NCNN 输出文件须为 PNG、JPEG 或 WebP / NCNN output file must end in .png, .jpg, .jpeg or .webp.'
}
$nativeFormat = $Format
if (-not $InputItem.PSIsContainer) {
    $nativeFormat = [IO.Path]::GetExtension($OutputPath).TrimStart('.').ToLowerInvariant()
    if ($nativeFormat -eq 'jpeg') { $nativeFormat = 'jpg' }
}
$nativeOutput = if ($InputItem.PSIsContainer) { 'out' } else { "out\image.$nativeFormat" }
$nativeInput = if ($InputItem.PSIsContainer) { 'in' } else { 'in\image' + $InputItem.Extension.ToLowerInvariant() }
$cliArgs = @('-i',$nativeInput,'-o',$nativeOutput,'-m','models','-n',$Model,'-s',$Scale,'-t',[string]$Tile)
if ($Gpu -and $Gpu -ne 'auto') { $cliArgs += @('-g',$Gpu) }
if ($Threads) { $cliArgs += @('-j',$Threads) }
$cliArgs += @('-f',$nativeFormat)
if ($UseTta) { $cliArgs += '-x' }
if ($UseVerbose) { $cliArgs += '-v' }
$backendExists = Test-Path -LiteralPath $Backend -PathType Leaf
$missingModels = @($modelPaths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
$names = [string[]]$inputs.Files.Name
[Array]::Sort($names, [StringComparer]::Ordinal)
$lastStem = ''
$jobs = @(for ($i = 0; $i -lt $names.Count; $i++) {
    $name = $names[$i]
    if ($InputItem.PSIsContainer) {
        $stem = [IO.Path]::GetFileNameWithoutExtension($name)
        $outputName = if ($stem -ceq $lastStem) { $name } else { $stem }
        $lastStem = $stem
        $stagedStem = 'image{0:D8}' -f $i
        @{
            input = Join-Path $InputPath $name
            output = Join-Path $OutputPath "$outputName.$Format"
            stageInput = "in\$stagedStem" + [IO.Path]::GetExtension($name).ToLowerInvariant()
            stageOutput = "out\$stagedStem.$Format"
        }
    } else {
        @{ input = $InputPath; output = $OutputPath; stageInput = $nativeInput; stageOutput = $nativeOutput }
    }
})
Assert-IUKImageDestinations $jobs $inputs.Files
if ($DryRun) {
    Write-IUKDryRunPlan ncnn $ConfigPath $InputPath $OutputPath $jobs @{
        executable = $Backend; arguments = $cliArgs; workingDirectory = 'temp/ncnn-job-<id>'
        installed = $backendExists; modelDirectory = $ModelDir; missingModelFiles = $missingModels
    }
    return
}
if (-not $backendExists) { throw "NCNN backend not installed: $Backend. Run Setup.cmd -Engine ncnn." }
if ($missingModels.Count) { throw "NCNN model files not found: $($missingModels -join ', ')" }
$logFile = New-IUKRunLog $Root 'ncnn' $LogPath
$work = Join-Path $Root ('temp\ncnn-job-' + [guid]::NewGuid().ToString('N'))
$workCreated = $false
Write-Host "Engine: NCNN / Real-ESRGAN | Model: $Model | Scale: x$Scale | Log: $logFile"
try {
    Initialize-IUKJobDirectory $work
    $workCreated = $true
    foreach ($subdir in 'in','out','models') {
        [void][IO.Directory]::CreateDirectory((Join-Path $work $subdir))
    }
    foreach ($path in $modelPaths) {
        [IO.File]::Copy($path, (Join-Path $work ('models\' + [IO.Path]::GetFileName($path))))
    }
    foreach ($job in $jobs) {
        Write-IUKRunLog $logFile 'ncnn' "$($job.stageInput) = $($job.input) -> $($job.output)"
        [IO.File]::Copy($job.input, (Join-Path $work $job.stageInput))
    }
    Invoke-IUKNativeImageTool $Backend $work $cliArgs $logFile 'ncnn'
    foreach ($job in $jobs) {
        try { Assert-IUKEncodedImage (Join-Path $work $job.stageOutput) }
        catch { throw "NCNN output failed for '$($job.input)': $_" }
    }
    foreach ($job in $jobs) {
        Publish-IUKImageFile (Join-Path $work $job.stageOutput) $job.output
    }
} catch {
    Write-IUKFailureLog $logFile 'ncnn' $_.Exception.Message
    throw "NCNN failed. Log: $logFile`n$($_.Exception.Message)"
} finally {
    if ($workCreated) { Remove-IUKJobDirectory $Root $work 'ncnn-job' }
}
Write-Host "Done: $OutputPath" -ForegroundColor Green
