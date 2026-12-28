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

function Build-IUKComfyBatchArguments {
    param(
        [Parameter(Mandatory = $true)] [string]$UpscaleScriptPath,
        [Parameter(Mandatory = $true)] [string]$ManifestPath,
        [Parameter(Mandatory = $true)] [hashtable]$Options,
        [switch]$ContinueOnError,
        [switch]$DryRun
    )
    $arguments = [System.Collections.Generic.List[string]]::new()
    [void]$arguments.Add('-NoProfile')
    [void]$arguments.Add('-File')
    [void]$arguments.Add($UpscaleScriptPath)
    [void]$arguments.Add('-Engine')
    [void]$arguments.Add('comfyui')
    [void]$arguments.Add('-ComfyManifestPath')
    [void]$arguments.Add($ManifestPath)
    if ($Options.ComfyEndpoint) { [void]$arguments.Add('-ComfyEndpoint'); [void]$arguments.Add([string]$Options.ComfyEndpoint) }
    if ($Options.ComfyInstance) { [void]$arguments.Add('-ComfyInstance'); [void]$arguments.Add([string]$Options.ComfyInstance) }
    if ($Options.ComfyPreset) { [void]$arguments.Add('-ComfyPreset'); [void]$arguments.Add([string]$Options.ComfyPreset) }
    if ($Options.ComfyWorkflow) { [void]$arguments.Add('-ComfyWorkflow'); [void]$arguments.Add([string]$Options.ComfyWorkflow) }
    if ($Options.ComfyParams -and $Options.ComfyParams.Count -gt 0) {
        $json = $Options.ComfyParams | ConvertTo-Json -Compress -Depth 6
        [void]$arguments.Add('-ComfyParamsJson')
        [void]$arguments.Add($json)
    }
    if ($ContinueOnError) { [void]$arguments.Add('-ContinueOnError') }
    if ($DryRun) { [void]$arguments.Add('-DryRun') }
    return @($arguments)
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

function Save-IUKQueueState {
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] $Queue,
        [Parameter(Mandatory = $true)] [string]$StatePath
    )
    $dir = Split-Path -Parent $StatePath
    if ($dir) { [void][IO.Directory]::CreateDirectory($dir) }
    $items = @(foreach ($q in $Queue) {
        if (-not $q) { continue }
        $resArr = @(foreach ($r in $q.Results) {
            if (-not $r) { continue }
            [ordered]@{
                Id = [string]$r.Id
                Label = [string]$r.Label
                Engine = [string]$r.Engine
                Model = [string]$r.Model
                FilePath = [string]$r.FilePath
                ElapsedMs = [double]($r.ElapsedMs ?? 0)
            }
        })
        [ordered]@{
            Id = [string]$q.Id
            InputPath = [string]$q.InputPath
            FileName = [string]$q.FileName
            Status = [string]$q.Status
            Engine = [string]$q.Engine
            PresetLabel = [string]$q.PresetLabel
            OutputPath = [string]$q.OutputPath
            ElapsedMs = [double]($q.ElapsedMs ?? 0)
            ErrorMessage = [string]$q.ErrorMessage
            Results = $resArr
        }
    })
    $payload = [ordered]@{
        version = 1
        saved_at = [DateTime]::UtcNow.ToString('o')
        items = $items
    }
    $json = $payload | ConvertTo-Json -Depth 8
    $tmp = "$StatePath.tmp"
    [IO.File]::WriteAllText($tmp, $json, [Text.UTF8Encoding]::new($false))
    [IO.File]::Move($tmp, $StatePath, $true)
}

function Restore-IUKQueueState {
    param(
        [Parameter(Mandatory = $true)] [string]$StatePath
    )
    $restored = [System.Collections.Generic.List[object]]::new()
    $recoveredCount = 0
    $skippedMissingCount = 0
    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        return @{ Items = @(); RecoveredCount = 0; SkippedMissingCount = 0 }
    }
    $raw = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return @{ Items = @(); RecoveredCount = 0; SkippedMissingCount = 0 }
    }
    $doc = $raw | ConvertFrom-Json -ErrorAction Stop
    foreach ($entry in $doc.items) {
        $inPath = [string]$entry.InputPath
        if ([string]::IsNullOrWhiteSpace($inPath) -or -not (Test-Path -LiteralPath $inPath -PathType Leaf)) {
            $skippedMissingCount++
            continue
        }
        $item = New-IUKQueueItem -InputPath $inPath -Engine ([string]($entry.Engine ?? 'anime4kcpp')) -PresetLabel ([string]($entry.PresetLabel ?? ''))
        if ($entry.Id) { $item.Id = [string]$entry.Id }
        $status = [string]($entry.Status ?? '待处理')
        if ($status -eq '处理中') {
            $status = '待处理'
            $recoveredCount++
        }
        $item.Status = $status
        $item.OutputPath = [string]($entry.OutputPath ?? '')
        $item.ElapsedMs = [double]($entry.ElapsedMs ?? 0)
        $item.ErrorMessage = [string]($entry.ErrorMessage ?? '')
        foreach ($r in $entry.Results) {
            if (-not $r) { continue }
            $fp = [string]$r.FilePath
            if ([string]::IsNullOrWhiteSpace($fp) -or -not (Test-Path -LiteralPath $fp -PathType Leaf)) { continue }
            [void]$item.Results.Add([pscustomobject]@{
                Id = [string]($r.Id ?? [guid]::NewGuid().ToString('N'))
                Label = [string]$r.Label
                Engine = [string]$r.Engine
                Model = [string]$r.Model
                FilePath = $fp
                ElapsedMs = [double]($r.ElapsedMs ?? 0)
            })
        }
        [void]$restored.Add($item)
    }
    return @{
        Items = $restored.ToArray()
        RecoveredCount = $recoveredCount
        SkippedMissingCount = $skippedMissingCount
    }
}

function Get-IUKImageSizeSafe([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $fs = $null
    $img = $null
    try {
        $fs = [IO.File]::OpenRead($Path)
        $img = [System.Drawing.Image]::FromStream($fs, $false, $false)
        return @{ Width = [int]$img.Width; Height = [int]$img.Height }
    } catch {
        return $null
    } finally {
        if ($img) { $img.Dispose() }
        if ($fs) { $fs.Dispose() }
    }
}

function Get-IUKQueueTelemetryRows {
    param([Parameter(Mandatory = $true)] [AllowEmptyCollection()] $Queue)

    foreach ($q in $Queue) {
        if (-not $q) { continue }
        $outPath = if ($q.Results.Count -gt 0 -and $q.Results[-1].FilePath) {
            $q.Results[-1].FilePath
        } else {
            $q.OutputPath
        }
        $inSize = Get-IUKImageSizeSafe -Path $q.InputPath
        $outSize = Get-IUKImageSizeSafe -Path $outPath
        $elapsedSec = if ($q.ElapsedMs -gt 0) { [math]::Round([double]$q.ElapsedMs / 1000.0, 3) } else { 0.0 }
        $mpPerSec = if ($elapsedSec -gt 0 -and $outSize) {
            [math]::Round((($outSize.Width * $outSize.Height) / 1000000.0) / $elapsedSec, 3)
        } else { 0.0 }
        [pscustomobject]@{
            FileName = $q.FileName
            InputPath = $q.InputPath
            OutputPath = $outPath
            Engine = $q.Engine
            Status = $q.Status
            ElapsedSec = $elapsedSec
            InputWidth = if ($inSize) { $inSize.Width }
            InputHeight = if ($inSize) { $inSize.Height }
            OutputWidth = if ($outSize) { $outSize.Width }
            OutputHeight = if ($outSize) { $outSize.Height }
            MegapixelsPerSec = $mpPerSec
            ErrorMessage = $q.ErrorMessage
        }
    }
}

function Export-IUKQueueReport {
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] $Queue,
        [Parameter(Mandatory = $true)] [string]$OutputPath
    )
    $dir = Split-Path -Parent $OutputPath
    if ($dir) { [void][IO.Directory]::CreateDirectory($dir) }
    $rows = @(Get-IUKQueueTelemetryRows -Queue $Queue)
    if ([IO.Path]::GetExtension($OutputPath) -eq '.json') {
        $json = ConvertTo-Json -InputObject $rows -Depth 4
        [IO.File]::WriteAllText($OutputPath, $json, [Text.UTF8Encoding]::new($false))
    } else {
        [string[]]$lines = @($rows | ConvertTo-Csv -NoTypeInformation)
        [IO.File]::WriteAllLines($OutputPath, $lines, [Text.UTF8Encoding]::new($true))
    }
    return [pscustomobject]@{ OutputPath = $OutputPath; RowCount = $rows.Count }
}
