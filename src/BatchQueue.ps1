function Initialize-IUKAsyncRunnerTypes {
    if ('ImageUpscaleKit.Execution.IukAsyncProcessRunner' -as [type]) {
        return
    }
    $refMap = @{}
    $psRefDir = Join-Path $PSHOME 'ref'
    if (Test-Path -LiteralPath $psRefDir -PathType Container) {
        foreach ($f in Get-ChildItem -LiteralPath $psRefDir -Filter '*.dll' -File) {
            $refMap[$f.Name] = $f.FullName
        }
    }
    foreach ($asm in [AppDomain]::CurrentDomain.GetAssemblies()) {
        if ($asm.IsDynamic -or [string]::IsNullOrEmpty($asm.Location)) { continue }
        $name = [IO.Path]::GetFileName($asm.Location)
        if (-not $refMap.ContainsKey($name)) {
            $refMap[$name] = $asm.Location
        }
    }
    $csPath = Join-Path $PSScriptRoot 'AsyncProcessRunner.cs'
    if (-not (Test-Path -LiteralPath $csPath -PathType Leaf)) {
        throw "AsyncProcessRunner.cs not found: $csPath"
    }
    $source = Get-Content -LiteralPath $csPath -Raw -Encoding UTF8
    Add-Type -ReferencedAssemblies @($refMap.Values) -TypeDefinition $source -Language CSharp
}

$Script:IUKSupportedImageExtensions = @('.png', '.jpg', '.jpeg', '.bmp', '.gif', '.webp', '.tif', '.tiff')

function Expand-IUKDroppedPaths {
    param(
        [string[]]$Paths
    )
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $result = [System.Collections.Generic.List[string]]::new()

    foreach ($raw in @($Paths)) {
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        if (-not (Test-Path -LiteralPath $raw)) { continue }
        $full = [IO.Path]::GetFullPath($raw)
        $item = Get-Item -LiteralPath $full
        if ($item.PSIsContainer) {
            $children = Get-ChildItem -LiteralPath $item.FullName -File |
                Where-Object { $_.Extension.ToLowerInvariant() -in $Script:IUKSupportedImageExtensions } |
                Sort-Object Name
            foreach ($c in $children) {
                if ($seen.Add($c.FullName)) {
                    [void]$result.Add($c.FullName)
                }
            }
        } elseif ($item.Extension.ToLowerInvariant() -in $Script:IUKSupportedImageExtensions) {
            if ($seen.Add($item.FullName)) {
                [void]$result.Add($item.FullName)
            }
        }
    }
    return @($result)
}

function New-IUKQueueItem {
    param(
        [Parameter(Mandatory = $true)] [string]$InputPath,
        [string]$Engine = 'anime4kcpp',
        [string]$PresetLabel = ''
    )
    $full = [IO.Path]::GetFullPath($InputPath)
    return [pscustomobject]@{
        Id = [guid]::NewGuid().ToString('N')
        InputPath = $full
        FileName = [IO.Path]::GetFileName($full)
        Status = '待处理'
        Engine = $Engine
        PresetLabel = $PresetLabel
        OutputPath = ''
        ElapsedMs = 0.0
        ErrorMessage = ''
        Results = [System.Collections.Generic.List[object]]::new()
    }
}

function Resolve-IUKItemOutputPath {
    param(
        [Parameter(Mandatory = $true)] [string]$InputPath,
        [string]$OutputDir,
        [string]$Engine = 'anime4kcpp',
        [string]$Suffix = '_upscaled',
        [string]$Format = 'png',
        [string]$ExistingPolicy = 'rename',
        [hashtable]$UsedPaths = $null
    )
    $fullInput = [IO.Path]::GetFullPath($InputPath)
    $inputDir = Split-Path -Parent $fullInput
    $baseName = [IO.Path]::GetFileNameWithoutExtension($fullInput)

    $targetDir = if ([string]::IsNullOrWhiteSpace($OutputDir)) { $inputDir } else { [IO.Path]::GetFullPath($OutputDir) }
    $effSuffix = switch ($Engine) {
        'anime4kcpp' { '_acnet_x2' }
        'realcugan' { '_realcugan' }
        'comfyui' { '_comfyui' }
        default { if ($Suffix) { $Suffix } else { '_upscaled' } }
    }
    $ext = if ($Engine -in @('anime4kcpp', 'magpie', 'comfyui')) { 'png' } elseif ($Format) { $Format.TrimStart('.').ToLowerInvariant() } else { 'png' }

    $candidate = [IO.Path]::Combine($targetDir, $baseName + $effSuffix + '.' + $ext)
    if ($candidate -eq $fullInput) {
        $candidate = [IO.Path]::Combine($targetDir, $baseName + '_out.' + $ext)
    }

    if ($ExistingPolicy -eq 'rename') {
        $n = 1
        while ((Test-Path -LiteralPath $candidate) -or ($UsedPaths -and $UsedPaths.ContainsKey($candidate))) {
            $candidate = [IO.Path]::Combine($targetDir, ('{0}{1}_{2}.{3}' -f $baseName, $effSuffix, $n, $ext))
            $n++
        }
    }
    if ($UsedPaths) {
        $UsedPaths[$candidate] = $true
    }
    return $candidate
}

function Build-IUKUpscaleArguments {
    param(
        [Parameter(Mandatory = $true)] [string]$UpscaleScriptPath,
        [Parameter(Mandatory = $true)] $Item,
        [Parameter(Mandatory = $true)] [hashtable]$Options,
        [switch]$DryRun
    )
    $engine = [string]$Options.Engine
    $arguments = [System.Collections.Generic.List[string]]::new()
    [void]$arguments.Add('-NoProfile')
    [void]$arguments.Add('-File')
    [void]$arguments.Add($UpscaleScriptPath)
    [void]$arguments.Add('-InputPath')
    [void]$arguments.Add([string]$Item.InputPath)
    [void]$arguments.Add('-Engine')
    [void]$arguments.Add($engine)

    if ($Item.OutputPath) {
        [void]$arguments.Add('-OutputPath')
        [void]$arguments.Add([string]$Item.OutputPath)
    }

    if ($engine -eq 'anime4kcpp') {
        if ($Options.AcModel) { [void]$arguments.Add('-Model'); [void]$arguments.Add([string]$Options.AcModel) }
        [void]$arguments.Add('-Scale'); [void]$arguments.Add('2')
        if ($Options.AcProcessor) { [void]$arguments.Add('-AcProcessor'); [void]$arguments.Add([string]$Options.AcProcessor) }
        if ($null -ne $Options.AcDevice) { [void]$arguments.Add('-AcDevice'); [void]$arguments.Add([string]$Options.AcDevice) }
        if ($Options.AcBatchSize) { [void]$arguments.Add('-AcBatchSize'); [void]$arguments.Add([string]$Options.AcBatchSize) }
        if ($Options.ExistingOutput) { [void]$arguments.Add('-ExistingOutput'); [void]$arguments.Add([string]$Options.ExistingOutput) }
    } elseif ($engine -eq 'ncnn') {
        if ($Options.NcnnModel) { [void]$arguments.Add('-Model'); [void]$arguments.Add([string]$Options.NcnnModel) }
        if ($Options.NcnnScale) { [void]$arguments.Add('-Scale'); [void]$arguments.Add([string]$Options.NcnnScale) }
        if ($null -ne $Options.NcnnTile) { [void]$arguments.Add('-Tile'); [void]$arguments.Add([string]$Options.NcnnTile) }
        if ($Options.NcnnGpu) { [void]$arguments.Add('-Gpu'); [void]$arguments.Add([string]$Options.NcnnGpu) }
        if ($Options.NcnnThreads) { [void]$arguments.Add('-Threads'); [void]$arguments.Add([string]$Options.NcnnThreads) }
        if ($Options.NcnnTta) { [void]$arguments.Add('-Tta') } else { [void]$arguments.Add('-NoTta') }
    } elseif ($engine -eq 'magpie') {
        $sel = if ($Options.MagpieSelectionType) { [string]$Options.MagpieSelectionType } else { 'mode' }
        [void]$arguments.Add('-MagpieSelectionType'); [void]$arguments.Add($sel)
        if ($Options.MagpieScale) { [void]$arguments.Add('-Scale'); [void]$arguments.Add([string]$Options.MagpieScale) }
        if ($sel -eq 'effect') {
            if ($Options.MagpieEffect) { [void]$arguments.Add('-MagpieEffect'); [void]$arguments.Add([string]$Options.MagpieEffect) }
        } elseif ($sel -eq 'family') {
            if ($Options.MagpieFamily) { [void]$arguments.Add('-MagpieFamily'); [void]$arguments.Add([string]$Options.MagpieFamily) }
            if ($Options.MagpieTier) { [void]$arguments.Add('-MagpieTier'); [void]$arguments.Add([string]$Options.MagpieTier) }
        } else {
            if ($Options.MagpieMode) { [void]$arguments.Add('-MagpieMode'); [void]$arguments.Add([string]$Options.MagpieMode) }
            if ($Options.MagpieTier) { [void]$arguments.Add('-MagpieTier'); [void]$arguments.Add([string]$Options.MagpieTier) }
        }
    } elseif ($engine -eq 'realcugan') {
        if ($Options.RealCuganModel) { [void]$arguments.Add('-Model'); [void]$arguments.Add([string]$Options.RealCuganModel) }
        if ($Options.RealCuganScale) { [void]$arguments.Add('-Scale'); [void]$arguments.Add([string]$Options.RealCuganScale) }
        if ($null -ne $Options.RealCuganNoiseLevel) { [void]$arguments.Add('-NoiseLevel'); [void]$arguments.Add([string]$Options.RealCuganNoiseLevel) }
        if ($null -ne $Options.RealCuganSyncGap) { [void]$arguments.Add('-SyncGap'); [void]$arguments.Add([string]$Options.RealCuganSyncGap) }
        if ($null -ne $Options.RealCuganTile) { [void]$arguments.Add('-Tile'); [void]$arguments.Add([string]$Options.RealCuganTile) }
        if ($Options.RealCuganGpu) { [void]$arguments.Add('-Gpu'); [void]$arguments.Add([string]$Options.RealCuganGpu) }
        if ($Options.RealCuganFormat) { [void]$arguments.Add('-Format'); [void]$arguments.Add([string]$Options.RealCuganFormat) }
        if ($Options.RealCuganTta) { [void]$arguments.Add('-Tta') } else { [void]$arguments.Add('-NoTta') }
    } elseif ($engine -eq 'comfyui') {
        if ($Options.ComfyEndpoint) { [void]$arguments.Add('-ComfyEndpoint'); [void]$arguments.Add([string]$Options.ComfyEndpoint) }
        if ($Options.ComfyInstance) { [void]$arguments.Add('-ComfyInstance'); [void]$arguments.Add([string]$Options.ComfyInstance) }
        if ($Options.ComfyPreset) { [void]$arguments.Add('-ComfyPreset'); [void]$arguments.Add([string]$Options.ComfyPreset) }
        if ($Options.ComfyWorkflow) { [void]$arguments.Add('-ComfyWorkflow'); [void]$arguments.Add([string]$Options.ComfyWorkflow) }
        if ($Options.ComfyParams -and $Options.ComfyParams.Count -gt 0) {
            $json = $Options.ComfyParams | ConvertTo-Json -Compress -Depth 6
            [void]$arguments.Add('-ComfyParamsJson')
            [void]$arguments.Add($json)
        }
    }

    if ($DryRun) { [void]$arguments.Add('-DryRun') }
    return $arguments.ToArray()
}

function Get-IUKQueueSummary {
    param(
        [System.Collections.IEnumerable]$Items
    )
    $summary = @{
        Total = 0
        Pending = 0
        Running = 0
        Completed = 0
        Failed = 0
        Cancelled = 0
    }
    foreach ($it in $Items) {
        if ($null -eq $it) { continue }
        $summary.Total++
        switch ([string]$it.Status) {
            '待处理' { $summary.Pending++ }
            '处理中' { $summary.Running++ }
            '已完成' { $summary.Completed++ }
            '失败' { $summary.Failed++ }
            '已取消' { $summary.Cancelled++ }
        }
    }
    return $summary
}
