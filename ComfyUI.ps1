param(
    [string]$InputPath,
    [string]$OutputPath,
    [string]$ApiUrl,
    [string]$InstanceName,
    [string]$PresetName,
    [string]$WorkflowPath,
    [string]$WorkflowMapPath,
    [hashtable]$WorkflowParams,
    [string]$LogPath,
    [switch]$DryRun,
    [string]$ManifestPath,
    [switch]$ContinueOnError
)

$Script:IUKComfyObjectInfoCache = @{}
$Script:IUKComfyKnownNodeHints = @{
    'UltimateSDUpscale' = '请安装 ComfyUI_UltimateSDUpscale: https://github.com/ssitu/ComfyUI_UltimateSDUpscale'
    'UltimateSDUpscaleNoUpscale' = '请安装 ComfyUI_UltimateSDUpscale: https://github.com/ssitu/ComfyUI_UltimateSDUpscale'
    'SUPIR_model_loader_v2' = '请安装 ComfyUI-SUPIR: https://github.com/kijai/ComfyUI-SUPIR'
    'SUPIR_first_stage' = '请安装 ComfyUI-SUPIR: https://github.com/kijai/ComfyUI-SUPIR'
    'SUPIR_conditioner' = '请安装 ComfyUI-SUPIR: https://github.com/kijai/ComfyUI-SUPIR'
    'SUPIR_sample' = '请安装 ComfyUI-SUPIR: https://github.com/kijai/ComfyUI-SUPIR'
    'SUPIR_decode' = '请安装 ComfyUI-SUPIR: https://github.com/kijai/ComfyUI-SUPIR'
}

function Convert-IUKHttpToWsUrl([string]$HttpUrl) {
    $u = $HttpUrl.TrimEnd('/')
    if ($u -match '^https://') { return ($u -replace '^https://', 'wss://') }
    return ($u -replace '^http://', 'ws://')
}

function Get-IUKComfyBackendFamily($SystemInfo) {
    if (-not $SystemInfo) { return 'Unknown' }
    $devices = @($SystemInfo.devices)
    if ($devices.Count -eq 0 -or -not $devices[0]) { return 'Unknown' }

    # ComfyUI lists its active device first; the PyTorch build and secondary
    # adapters do not tell us which device is actually running inference.
    $deviceType = ([string]($devices[0].type ?? '')).Trim().ToLowerInvariant()
    switch ($deviceType) {
        'xpu' { return 'XPU' }
        'cuda' { return 'CUDA' }
        'mps' { return 'MPS' }
        'cpu' { return 'CPU' }
        default { return 'Unknown' }
    }
}

function Test-IUKComfyUIConnection {
    param(
        [string]$ApiUrl = 'http://127.0.0.1:8188',
        [int]$TimeoutSec = 5,
        [switch]$IncludeObjectInfo,
        [switch]$SkipObjectInfo
    )
    $base = if ($ApiUrl) { $ApiUrl.TrimEnd('/') } else { 'http://127.0.0.1:8188' }
    try {
        $stats = Invoke-RestMethod -Uri "$base/system_stats" -Method Get -TimeoutSec $TimeoutSec
        $objInfo = $null
        $nodeCount = 0
        if (-not $SkipObjectInfo) {
            try {
                $objInfo = Invoke-RestMethod -Uri "$base/object_info" -Method Get -TimeoutSec ([Math]::Max($TimeoutSec, 8))
                if ($objInfo) {
                    $Script:IUKComfyObjectInfoCache[$base] = $objInfo
                    $nodeCount = @($objInfo.PSObject.Properties).Count
                }
            } catch {
                Write-Verbose "Could not read ComfyUI node metadata at ${base}: $_"
            }
        } elseif ($Script:IUKComfyObjectInfoCache.ContainsKey($base)) {
            $nodeCount = @($Script:IUKComfyObjectInfoCache[$base].PSObject.Properties).Count
        }
        $devs = @($stats.devices)
        $primary = if ($devs.Count -gt 0) { $devs[0] } else { $null }
        $vramTotal = if ($primary -and $primary.vram_total) { [math]::Round(([double]$primary.vram_total) / 1MB, 1) } else { 0.0 }
        $vramFree = if ($primary -and $primary.vram_free) { [math]::Round(([double]$primary.vram_free) / 1MB, 1) } else { 0.0 }
        $family = Get-IUKComfyBackendFamily $stats
        return [pscustomobject]@{
            Connected = $true
            ApiUrl = $base
            ComfyVersion = [string]($stats.system.comfyui_version ?? 'unknown')
            PyTorchVersion = [string]($stats.system.pytorch_version ?? 'unknown')
            Os = [string]($stats.system.os ?? 'unknown')
            Devices = $devs
            BackendFamily = $family
            PrimaryDeviceName = [string]($primary.name ?? 'Unknown Device')
            VramTotalMb = $vramTotal
            VramFreeMb = $vramFree
            NodeCount = $nodeCount
            ObjectInfo = if ($IncludeObjectInfo) { $objInfo } else { $null }
            Error = ''
        }
    } catch {
        return [pscustomobject]@{
            Connected = $false
            ApiUrl = $base
            ComfyVersion = ''
            PyTorchVersion = ''
            Os = ''
            Devices = @()
            BackendFamily = 'Unknown'
            PrimaryDeviceName = ''
            VramTotalMb = 0.0
            VramFreeMb = 0.0
            NodeCount = 0
            ObjectInfo = $null
            Error = $_.Exception.Message
        }
    }
}

function Get-IUKComfyUIObjectInfo {
    param(
        [string]$ApiUrl = 'http://127.0.0.1:8188',
        [switch]$ForceRefresh,
        [int]$TimeoutSec = 10
    )
    $base = $ApiUrl.TrimEnd('/')
    if (-not $ForceRefresh -and $Script:IUKComfyObjectInfoCache.ContainsKey($base)) {
        return $Script:IUKComfyObjectInfoCache[$base]
    }
    $info = Invoke-RestMethod -Uri "$base/object_info" -Method Get -TimeoutSec $TimeoutSec
    $Script:IUKComfyObjectInfoCache[$base] = $info
    return $info
}

function Find-IUKComfyUIInstall {
    param(
        [Parameter(Mandatory = $true)] [string]$InstallDir
    )
    if ([string]::IsNullOrWhiteSpace($InstallDir) -or -not (Test-Path -LiteralPath $InstallDir -PathType Container)) {
        return [pscustomobject]@{
            Found = $false
            InstallDir = $InstallDir
            MainPyPath = ''
            PythonPath = ''
            Launchers = @()
            DetectedFlavor = 'Missing'
            RecommendedArgs = ''
            NeedsManualOverride = $true
            Message = "目录不存在: $InstallDir"
        }
    }

    $root = [IO.Path]::GetFullPath($InstallDir)
    $mainCandidates = @(
        (Join-Path $root 'ComfyUI\main.py'),
        (Join-Path $root 'main.py')
    )
    $mainPy = $mainCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    $pythonCandidates = @(
        (Join-Path $root 'python_embeded\python.exe'),
        (Join-Path $root 'python_embedded\python.exe'),
        (Join-Path $root '.venv\Scripts\python.exe'),
        (Join-Path $root 'venv\Scripts\python.exe'),
        (Join-Path $root 'env\Scripts\python.exe'),
        (Join-Path $root 'ComfyUI\.venv\Scripts\python.exe'),
        (Join-Path $root 'ComfyUI\venv\Scripts\python.exe')
    )
    $pythonExe = $pythonCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    $launcherNames = @('RUN_Launcher.bat', 'run_intel_xpu.bat', 'run_xpu.bat', 'run_nvidia_gpu.bat', 'run_cpu.bat', 'run.bat')
    $foundLaunchers = @()
    foreach ($ln in $launcherNames) {
        $lp = Join-Path $root $ln
        if (Test-Path -LiteralPath $lp -PathType Leaf) { $foundLaunchers += $lp }
    }
    # Also scan top-level *.bat files referencing main.py or python
    foreach ($bat in @(Get-ChildItem -LiteralPath $root -Filter '*.bat' -File -ErrorAction SilentlyContinue)) {
        if ($foundLaunchers -notcontains $bat.FullName) { $foundLaunchers += $bat.FullName }
    }

    $flavor = 'Unknown'
    $launcherText = ''
    foreach ($l in $foundLaunchers) {
        try { $launcherText += "`n" + (Get-Content -LiteralPath $l -Raw -ErrorAction SilentlyContinue) } catch {}
    }
    if ($foundLaunchers -match 'xpu' -or $launcherText -match '(?i)(xpu|oneapi|ipex|WinPortable-XPU)') {
        $flavor = 'XPU'
    } elseif ($foundLaunchers -match 'nvidia' -or $launcherText -match '(?i)(nvidia|cuda)') {
        $flavor = 'CUDA'
    } elseif ($pythonExe -match 'python_embeded') {
        $flavor = 'Portable'
    } elseif ($pythonExe -match 'venv|\.venv|env') {
        $flavor = 'Venv'
    }

    $recArgs = if ($pythonExe -match 'python_embeded') { '-s "{0}" --windows-standalone-build' -f $mainPy }
               elseif ($mainPy) { '"{0}"' -f $mainPy }
               else { '' }

    $found = (-not [string]::IsNullOrEmpty($mainPy)) -and ((-not [string]::IsNullOrEmpty($pythonExe)) -or $foundLaunchers.Count -gt 0)
    $needsManual = [string]::IsNullOrEmpty($mainPy) -or [string]::IsNullOrEmpty($pythonExe)

    $msg = if ($found -and -not $needsManual) {
        "识别成功 [$flavor]：Python=$pythonExe | Entry=$mainPy"
    } elseif ($found) {
        "部分识别 [$flavor]：发现启动脚本但未自动定位全部路径，建议确认启动配置。"
    } else {
        '未能自动识别 ComfyUI 入口或 Python 环境，请手动指定启动脚本或 Python 路径。'
    }

    return [pscustomobject]@{
        Found = $found
        InstallDir = $root
        MainPyPath = [string]($mainPy ?? '')
        PythonPath = [string]($pythonExe ?? '')
        Launchers = $foundLaunchers
        DetectedFlavor = $flavor
        RecommendedArgs = $recArgs
        NeedsManualOverride = $needsManual
        Message = $msg
    }
}

function Start-IUKComfyUIInstance {
    param(
        [Parameter(Mandatory = $true)] $Instance,
        [int]$WaitReadySec = 60,
        [string]$Root = $PSScriptRoot
    )
    $apiUrl = if ($Instance.api_url) { ([string]$Instance.api_url).TrimEnd('/') } else { 'http://127.0.0.1:8188' }
    $probe = Test-IUKComfyUIConnection -ApiUrl $apiUrl -TimeoutSec 2
    if ($probe.Connected) {
        return [pscustomobject]@{ AlreadyRunning = $true; Process = $null; LogFile = ''; Ready = $true; ConnectionInfo = $probe }
    }

    $installDir = [string]($Instance.install_dir ?? '')
    if ($installDir) { $installDir = [IO.Path]::GetFullPath($installDir, $Root) }
    $detected = if ($installDir) { Find-IUKComfyUIInstall -InstallDir $installDir } else { $null }

    $pythonPath = if ($Instance.python_path) { [string]$Instance.python_path } elseif ($detected) { [string]$detected.PythonPath } else { '' }
    $startupScript = [string]($Instance.startup_script ?? '')
    $startupArgs = [string]($Instance.startup_args ?? '')
    $pathBase = if ($installDir) { $installDir } else { $Root }
    if ($pythonPath) { $pythonPath = [IO.Path]::GetFullPath($pythonPath, $pathBase) }
    if ($startupScript) {
        $startupScript = [IO.Path]::GetFullPath($startupScript, $pathBase)
        if (-not [IO.File]::Exists($startupScript)) { throw "ComfyUI startup script not found: $startupScript" }
    }

    $logDir = Join-Path $Root 'logs'
    [void][IO.Directory]::CreateDirectory($logDir)
    $stamp = '{0:yyyyMMdd-HHmmss-fff}-{1}' -f [DateTime]::Now, [guid]::NewGuid().ToString('N').Substring(0, 8)
    $safeName = ([string]($Instance.name ?? 'comfyui')) -replace '[^\w\-]', '_'
    $outLog = Join-Path $logDir "comfyui-$safeName-$stamp.stdout.log"
    $errLog = Join-Path $logDir "comfyui-$safeName-$stamp.stderr.log"

    $workDir = if ($installDir -and (Test-Path -LiteralPath $installDir -PathType Container)) { $installDir }
               elseif ($startupScript -and (Test-Path -LiteralPath $startupScript)) { Split-Path -Parent $startupScript }
               else { $Root }

    $startArgs = @{
        WorkingDirectory = $workDir; WindowStyle = 'Hidden'; RedirectStandardOutput = $outLog
        RedirectStandardError = $errLog; PassThru = $true; ErrorAction = 'Stop'
    }
    if ($startupScript -and (Test-Path -LiteralPath $startupScript -PathType Leaf)) {
        if ($startupScript -match '\.(bat|cmd)$') {
            if ($startupScript.Contains('%')) { throw 'Use a Python entry point when the batch launcher path contains %.' }
            $startArgs.FilePath = $env:ComSpec
            # /s removes the outer pair, leaving the launcher path quoted for cmd.
            $startArgs.ArgumentList = '/d /v:off /s /c ""{0}" {1}"' -f $startupScript, $startupArgs
        } else {
            if (-not $pythonPath -or -not [IO.File]::Exists($pythonPath)) { throw "ComfyUI Python executable not found: $pythonPath" }
            $startArgs.FilePath = $pythonPath
            $startArgs.ArgumentList = ('-X utf8 "{0}" {1}' -f $startupScript, $startupArgs).Trim()
        }
    } else {
        if (-not $pythonPath -or -not (Test-Path -LiteralPath $pythonPath -PathType Leaf)) {
            throw "ComfyUI Python executable not found. Configure python_path or startup_script for instance '$($Instance.name)'."
        }
        $mainPy = if ($detected -and $detected.MainPyPath) { $detected.MainPyPath } else { throw 'ComfyUI main.py not found.' }
        $isEmbed = ($pythonPath -match 'python_embeded|python_embedded')
        $prefix = if ($isEmbed) { '-X utf8 -s ' } else { '-X utf8 ' }
        $argsStr = "${prefix}`"$mainPy`" $startupArgs".Trim()
        $startArgs.FilePath = $pythonPath
        $startArgs.ArgumentList = $argsStr
    }

    $proc = $null
    $readyInfo = $null
    try {
        $proc = Start-Process @startArgs
        $deadline = [DateTime]::UtcNow.AddSeconds($WaitReadySec)
        while ([DateTime]::UtcNow -lt $deadline) {
            if ($proc.HasExited) {
                $errText = Get-Content -LiteralPath $errLog -Encoding UTF8 -Tail 12 -ErrorAction SilentlyContinue
                throw "ComfyUI exited unexpectedly (code $($proc.ExitCode)).`n$($errText -join "`n")"
            }
            $check = Test-IUKComfyUIConnection -ApiUrl $apiUrl -TimeoutSec 2 -SkipObjectInfo
            if ($check.Connected) {
                $readyInfo = $check
                break
            }
            Start-Sleep -Milliseconds 500
        }
        if (-not $readyInfo) { throw "Timed out waiting for ComfyUI at $apiUrl after ${WaitReadySec}s." }
        $readyInfo = Test-IUKComfyUIConnection -ApiUrl $apiUrl -TimeoutSec 2 -IncludeObjectInfo
        if (-not $readyInfo.Connected) { throw "ComfyUI stopped responding during startup: $($readyInfo.Error)" }
    } catch {
        Stop-IUKComfyUIInstance $proc
        if ($proc) { $proc.Dispose() }
        throw "ComfyUI startup failed. Logs: $outLog / $errLog`n$($_.Exception.Message)"
    }

    return [pscustomobject]@{
        AlreadyRunning = $false
        Process = $proc
        LogFile = $outLog
        ErrorLogFile = $errLog
        Ready = $true
        ConnectionInfo = $readyInfo
    }
}

function Stop-IUKComfyUIInstance {
    param($Process)
    if ($null -eq $Process) { return }
    try {
        if (-not $Process.HasExited) {
            $Process.Kill($true)
            if (-not $Process.WaitForExit(3000)) { Write-Warning "ComfyUI process did not exit (PID $($Process.Id))." }
        }
    } catch { Write-Warning "Could not stop ComfyUI process: $_" }
}

function Get-IUKComfyPresets {
    param(
        [string]$Root = $PSScriptRoot
    )
    $dir = Join-Path $Root 'workflows\presets'
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return @() }
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($f in Get-ChildItem -LiteralPath $dir -Filter '*.json' -File | Sort-Object Name) {
        try {
            $obj = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $wfRel = [string]($obj.workflow ?? '')
            $mapRel = [string]($obj.workflow_map ?? '')
            $wfAbs = if ($wfRel) { if ([IO.Path]::IsPathRooted($wfRel)) { $wfRel } else { [IO.Path]::GetFullPath((Join-Path $Root $wfRel)) } } else { '' }
            $mapAbs = if ($mapRel) { if ([IO.Path]::IsPathRooted($mapRel)) { $mapRel } else { [IO.Path]::GetFullPath((Join-Path $Root $mapRel)) } } else { '' }
            [void]$list.Add([pscustomobject]@{
                Id = $f.BaseName
                Name = [string]($obj.name ?? $f.BaseName)
                Category = [string]($obj.category ?? 'general')
                Description = [string]($obj.description ?? '')
                PresetPath = $f.FullName
                WorkflowPath = $wfAbs
                WorkflowMapPath = $mapAbs
                Defaults = $obj.defaults
                Compatibility = $obj.compatibility
                Raw = $obj
            })
        } catch { Write-Warning "Could not read ComfyUI preset '$($f.FullName)': $_" }
    }
    return $list.ToArray()
}

function Resolve-IUKComfyNodeId {
    param(
        [Parameter(Mandatory = $true)] $WorkflowObj,
        [Parameter(Mandatory = $true)] $Selector
    )
    if ($Selector -is [string]) {
        if ($WorkflowObj.PSObject.Properties[$Selector]) { return $Selector }
        # Fall back to matching class_type
        foreach ($prop in $WorkflowObj.PSObject.Properties) {
            if ([string]$prop.Value.class_type -eq $Selector) { return $prop.Name }
        }
        return $null
    }

    if ($Selector.node_id -and $WorkflowObj.PSObject.Properties[[string]$Selector.node_id]) {
        return [string]$Selector.node_id
    }

    $targetClass = [string]($Selector.class_type ?? '')
    $titlePat = [string]($Selector.title_pattern ?? '')
    foreach ($prop in $WorkflowObj.PSObject.Properties) {
        $node = $prop.Value
        if ($null -eq $node -or -not $node.PSObject.Properties['class_type']) { continue }
        if ($targetClass -and [string]$node.class_type -ne $targetClass) { continue }
        if ($titlePat) {
            $title = [string]($node._meta.title ?? '')
            if ($title -notmatch $titlePat) { continue }
        }
        return $prop.Name
    }
    return $null
}

function Convert-IUKParamValue($Value, [string]$Type) {
    switch ($Type) {
        'int' { return [int]$Value }
        'float' { return [double]$Value }
        'bool' {
            if ($Value -is [bool]) { return $Value }
            if ($Value -is [string]) { return ($Value -match '^(true|1|yes)$') }
            return [bool]$Value
        }
        default { return [string]$Value }
    }
}

function Apply-IUKComfyWorkflowMapping {
    param(
        [Parameter(Mandatory = $true)] $WorkflowObj,
        $MappingObj,
        [hashtable]$ParamValues = @{},
        [string]$UploadedImageName
    )
    $cloned = ($WorkflowObj | ConvertTo-Json -Depth 30) | ConvertFrom-Json
    $applied = [ordered]@{}
    $outputNodeId = $null

    if ($MappingObj) {
        if ($MappingObj.input_image -and $UploadedImageName) {
            $inNodeId = Resolve-IUKComfyNodeId $cloned $MappingObj.input_image
            if (-not $inNodeId) { throw "Could not resolve input_image node in workflow." }
            $field = if ($MappingObj.input_image.input) { [string]$MappingObj.input_image.input } else { 'image' }
            $cloned.$inNodeId.inputs.$field = $UploadedImageName
            $applied['input_image'] = "$inNodeId.$field=$UploadedImageName"
        }
        if ($MappingObj.output_node) {
            $outputNodeId = Resolve-IUKComfyNodeId $cloned $MappingObj.output_node
            if (-not $outputNodeId) { throw 'Could not resolve output_node in workflow.' }
        }
        if ($MappingObj.parameters) {
            foreach ($p in $MappingObj.parameters.PSObject.Properties) {
                $key = $p.Name
                $spec = $p.Value
                if (-not $ParamValues.ContainsKey($key)) { continue }
                $nid = Resolve-IUKComfyNodeId $cloned $spec
                if (-not $nid) { throw "Could not resolve node for mapped parameter '$key'." }
                $inpName = [string]($spec.input ?? $key)
                $coerced = Convert-IUKParamValue $ParamValues[$key] ([string]($spec.type ?? 'string'))
                $cloned.$nid.inputs | Add-Member -NotePropertyName $inpName -NotePropertyValue $coerced -Force
                $applied[$key] = $coerced
            }
        }
    } else {
        if ($UploadedImageName) {
            $loadId = Resolve-IUKComfyNodeId $cloned @{ class_type = 'LoadImage' }
            if ($loadId) {
                $cloned.$loadId.inputs.image = $UploadedImageName
                $applied['input_image'] = "$loadId.image=$UploadedImageName"
            }
        }
        if ($ParamValues -and $ParamValues.ContainsKey('upscale_model') -and $ParamValues['upscale_model']) {
            $upId = Resolve-IUKComfyNodeId $cloned @{ class_type = 'UpscaleModelLoader' }
            if ($upId) {
                $cloned.$upId.inputs | Add-Member -NotePropertyName 'model_name' -NotePropertyValue ([string]$ParamValues['upscale_model']) -Force
                $applied['upscale_model'] = [string]$ParamValues['upscale_model']
            }
        }
        $outputNodeId = Resolve-IUKComfyNodeId $cloned @{ class_type = 'SaveImage' }
        if (-not $outputNodeId) {
            $outputNodeId = Resolve-IUKComfyNodeId $cloned @{ class_type = 'PreviewImage' }
        }
    }

    if (-not $outputNodeId) {
        $outputNodeId = Resolve-IUKComfyNodeId $cloned @{ class_type = 'SaveImage' }
    }

    return [pscustomobject]@{
        Workflow = $cloned
        OutputNodeId = $outputNodeId
        AppliedParams = $applied
    }
}

function Format-IUKComfyError {
    param(
        [string]$RawError,
        [string]$BackendFamily = 'Unknown'
    )
    $msg = [string]($RawError ?? '')
    if ($msg -match '(?i)(torch not compiled with cuda|no cuda gpus|cuda.*required|xformers|triton|bitsandbytes|flash_attn|cublas|cudnn|cuda driver|cuda unavailable)') {
        return [pscustomobject]@{
            Category = 'CudaNodeIncompatible'
            Message = "检测到 CUDA 专用节点或依赖不兼容（非模型文件损坏）：当前 ComfyUI 设备类型为 $BackendFamily。建议切换兼容的通用/XPU 方案，或在 NVIDIA CUDA 环境执行。原始错误: $msg"
            RawError = $msg
        }
    }
    if ($msg -match '(?i)(out of memory|cuda error: out of memory|xpu.*out of memory|allocation on device|not enough memory)') {
        return [pscustomobject]@{
            Category = 'OutOfMemory'
            Message = "显存不足 (OOM)：请减小 Tile 尺寸、开启 Tiled VAE 或使用低显存预设。原始错误: $msg"
            RawError = $msg
        }
    }
    if ($msg -match '(?i)(value not in list|model.*not found|ckpt.*not found|upscale_model.*not found|no such file.*\.(safetensors|pth|ckpt|pt|bin))') {
        return [pscustomobject]@{
            Category = 'MissingModel'
            Message = "ComfyUI 缺少所需模型文件，请确认模型已放入 ComfyUI 对应 models 目录。原始错误: $msg"
            RawError = $msg
        }
    }
    if ($msg -match '(?i)(missing.*node|not exist|cannot execute because a node is missing)') {
        return [pscustomobject]@{
            Category = 'MissingNode'
            Message = "ComfyUI 缺少工作流所需自定义节点。原始错误: $msg"
            RawError = $msg
        }
    }
    return [pscustomobject]@{
        Category = 'WorkflowError'
        Message = "ComfyUI 执行失败: $msg"
        RawError = $msg
    }
}

function Get-IUKComfyInputOptions {
    param($FieldSpec)
    if ($null -eq $FieldSpec) { return $null }
    if ($FieldSpec -is [System.Array]) {
        if ($FieldSpec.Count -ge 1 -and ($FieldSpec[0] -is [System.Array])) {
            return ,(@($FieldSpec[0] | ForEach-Object { [string]$_ }))
        }
        if ($FieldSpec.Count -ge 2 -and [string]$FieldSpec[0] -eq 'COMBO' -and $null -ne $FieldSpec[1] -and $FieldSpec[1].PSObject.Properties['options']) {
            return ,(@($FieldSpec[1].options | ForEach-Object { [string]$_ }))
        }
    }
    return $null
}

function Get-IUKComfyAvailableModels {
    param($ObjectInfo)
    $upscaleModels = @()
    $checkpoints = @()
    if ($ObjectInfo) {
        if ($ObjectInfo.PSObject.Properties['UpscaleModelLoader']) {
            $um = $ObjectInfo.UpscaleModelLoader
            if ($um.input -and $um.input.required -and $um.input.required.PSObject.Properties['model_name']) {
                $opts = Get-IUKComfyInputOptions $um.input.required.model_name
                if ($null -ne $opts) { $upscaleModels = @($opts | Sort-Object -Unique) }
            }
        }
        if ($ObjectInfo.PSObject.Properties['CheckpointLoaderSimple']) {
            $ck = $ObjectInfo.CheckpointLoaderSimple
            if ($ck.input -and $ck.input.required -and $ck.input.required.PSObject.Properties['ckpt_name']) {
                $opts = Get-IUKComfyInputOptions $ck.input.required.ckpt_name
                if ($null -ne $opts) { $checkpoints = @($opts | Sort-Object -Unique) }
            }
        }
    }
    return [pscustomobject]@{
        UpscaleModels = $upscaleModels
        Checkpoints = $checkpoints
    }
}

function Test-IUKComfyWorkflowPreflight {
    param(
        [Parameter(Mandatory = $true)] $WorkflowObj,
        [Parameter(Mandatory = $true)] $ObjectInfo,
        $SystemInfo = $null
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $missingNodes = [System.Collections.Generic.List[string]]::new()
    $missingModels = [System.Collections.Generic.List[string]]::new()

    $modelFieldNames = @('ckpt_name', 'model_name', 'supir_model', 'vae_name', 'lora_name')

    foreach ($prop in $WorkflowObj.PSObject.Properties) {
        $node = $prop.Value
        if ($null -eq $node -or -not $node.PSObject.Properties['class_type']) { continue }
        $cls = [string]$node.class_type
        if (-not $ObjectInfo.PSObject.Properties[$cls]) {
            if ($missingNodes -notcontains $cls) {
                [void]$missingNodes.Add($cls)
                $hint = if ($Script:IUKComfyKnownNodeHints.ContainsKey($cls)) { " ($($Script:IUKComfyKnownNodeHints[$cls]))" } else { '' }
                [void]$errors.Add("MissingNode: 节点 '$cls' 未安装$hint")
            }
            continue
        }

        $nodeSpec = $ObjectInfo.$cls
        if ($node.inputs -and $nodeSpec.input) {
            foreach ($mf in $modelFieldNames) {
                if (-not $node.inputs.PSObject.Properties[$mf]) { continue }
                $val = $node.inputs.$mf
                if ($val -is [System.Array]) { continue } # Connected link, not a filename
                $sVal = [string]$val
                if ([string]::IsNullOrWhiteSpace($sVal)) { continue }
                $fieldSpec = $null
                if ($nodeSpec.input.required -and $nodeSpec.input.required.PSObject.Properties[$mf]) {
                    $fieldSpec = $nodeSpec.input.required.$mf
                } elseif ($nodeSpec.input.optional -and $nodeSpec.input.optional.PSObject.Properties[$mf]) {
                    $fieldSpec = $nodeSpec.input.optional.$mf
                }
                $allowed = Get-IUKComfyInputOptions $fieldSpec
                if ($null -ne $allowed -and ($allowed -notcontains $sVal)) {
                    [void]$missingModels.Add($sVal)
                    if ($allowed.Count -eq 0) {
                        [void]$errors.Add("MissingModel: 节点 '$cls' 所需模型 '$sVal' 未在 ComfyUI 中找到（对应目录暂无模型，请通过「权重管理」下载后刷新/重启 ComfyUI）。")
                    } else {
                        $sample = ($allowed | Select-Object -First 5) -join ', '
                        if ($allowed.Count -gt 5) { $sample += ', ...' }
                        [void]$errors.Add("MissingModel: 节点 '$cls' 所需模型 '$sVal' 未在 ComfyUI 中找到（当前可用: $sample；请下载所需权重或在右侧「超分模型」切换已有模型）。")
                    }
                }
            }
        }
    }

    return [pscustomobject]@{
        Valid = ($errors.Count -eq 0)
        Errors = $errors.ToArray()
        Warnings = $warnings.ToArray()
        MissingNodes = $missingNodes.ToArray()
        MissingModels = $missingModels.ToArray()
    }
}

function Send-IUKComfyImage {
    param(
        [Parameter(Mandatory = $true)] [string]$ApiUrl,
        [Parameter(Mandatory = $true)] [string]$ImagePath,
        [Parameter(Mandatory = $true)] [Net.Http.HttpClient]$Client
    )
    $ext = [IO.Path]::GetExtension($ImagePath).ToLowerInvariant()
    $uploadName = 'iuk_' + [guid]::NewGuid().ToString('N') + $ext
    $multipart = [Net.Http.MultipartFormDataContent]::new()
    try {
        $fileContent = [Net.Http.StreamContent]::new([IO.File]::OpenRead($ImagePath))
        $multipart.Add($fileContent, 'image', $uploadName)
        $multipart.Add([Net.Http.StringContent]::new('false'), 'overwrite')
        $response = $Client.PostAsync("$ApiUrl/upload/image", $multipart).GetAwaiter().GetResult()
        try {
            $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            if (-not $response.IsSuccessStatusCode) {
                throw "ComfyUI image upload failed (HTTP $([int]$response.StatusCode)): $body"
            }
            $uploaded = ConvertFrom-Json -InputObject $body -ErrorAction Stop
            if (-not $uploaded.name) { throw "ComfyUI upload did not return a filename: $body" }
            return $uploaded
        } finally { $response.Dispose() }
    } finally { $multipart.Dispose() }
}

function Stop-IUKComfyTask {
    param(
        [Parameter(Mandatory = $true)] [string]$ApiUrl,
        [string]$PromptId,
        [switch]$QueueOnly
    )
    $base = $ApiUrl.TrimEnd('/')
    if (-not $QueueOnly) {
        Invoke-RestMethod -Uri "$base/interrupt" -Method Post -ContentType 'application/json' -Body '{}' -TimeoutSec 5 -ErrorAction Stop | Out-Null
    }
    if ($PromptId) {
        $body = @{ delete = @($PromptId) } | ConvertTo-Json -Compress
        Invoke-RestMethod -Uri "$base/queue" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 5 -ErrorAction Stop | Out-Null
    }
}

function Wait-IUKComfyPromptCompletion {
    param(
        [Parameter(Mandatory = $true)] [string]$ApiUrl,
        [Parameter(Mandatory = $true)] [string]$PromptId,
        [Parameter(Mandatory = $true)] [System.Net.WebSockets.ClientWebSocket]$WebSocket,
        [string]$BackendFamily = 'Unknown',
        [scriptblock]$OnProgress,
        [scriptblock]$ShouldCancel,
        [int]$TimeoutSec = 1800
    )
    $historyUrl = "$ApiUrl/history/$([Uri]::EscapeDataString($PromptId))"
    $buf = [byte[]]::new(16384)
    $seg = [ArraySegment[byte]]::new($buf)
    $messageBuffer = [IO.MemoryStream]::new()
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
    $nextHistoryCheck = [DateTime]::UtcNow.AddSeconds(1)
    $historyError = ''
    $receive = $null
    $useSocket = $WebSocket.State -eq [Net.WebSockets.WebSocketState]::Open

    try {
        while ([DateTime]::UtcNow -lt $deadline) {
            if ($ShouldCancel -and (& $ShouldCancel)) {
                # Avoid interrupting an unrelated active prompt on a shared server.
                try { Stop-IUKComfyTask -ApiUrl $ApiUrl -PromptId $PromptId -QueueOnly }
                catch { throw "ComfyUI wait cancelled for prompt '$PromptId'. Queue removal failed: $_" }
                throw "ComfyUI wait cancelled for prompt '$PromptId'. A prompt already running may finish on the server."
            }

            if ([DateTime]::UtcNow -ge $nextHistoryCheck) {
                $nextHistoryCheck = [DateTime]::UtcNow.AddSeconds(1)
                $history = $null
                try {
                    $history = Invoke-RestMethod -Uri $historyUrl -Method Get -TimeoutSec 5 -ErrorAction Stop
                    $historyError = ''
                } catch { $historyError = $_.Exception.Message }
                if ($history -and $history.PSObject.Properties[$PromptId]) {
                    $entry = $history.$PromptId
                    if ($entry.status.status_str -eq 'error') {
                        $raw = $entry.status.messages | ConvertTo-Json -Depth 20 -Compress
                        $formatted = Format-IUKComfyError -RawError $raw -BackendFamily $BackendFamily
                        throw "[$($formatted.Category)] $($formatted.Message)"
                    }
                    if ($entry.status.completed -eq $true -or ($null -eq $entry.status.completed -and $entry.outputs)) {
                        return $entry
                    }
                }
            }

            if (-not $useSocket) {
                Start-Sleep -Milliseconds 250
                continue
            }

            # A receive survives the polling interval. Cancelling it on each tick can abort the socket.
            try {
                if (-not $receive) { $receive = $WebSocket.ReceiveAsync($seg, [Threading.CancellationToken]::None) }
                $pendingTasks = [Threading.Tasks.Task[]]@($receive, [Threading.Tasks.Task]::Delay(250))
                $null = [Threading.Tasks.Task]::WhenAny($pendingTasks).GetAwaiter().GetResult()
                if (-not $receive.IsCompleted) { continue }
                $result = $receive.GetAwaiter().GetResult()
                $receive = $null
            } catch {
                Write-Verbose "ComfyUI progress socket closed for prompt '$PromptId': $_"
                $useSocket = $false
                continue
            }
            if ($result.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) {
                $useSocket = $false
                continue
            }
            if ($result.MessageType -ne [Net.WebSockets.WebSocketMessageType]::Text) { continue }
            $messageBuffer.Write($buf, 0, $result.Count)
            if (-not $result.EndOfMessage) { continue }
            $json = [Text.Encoding]::UTF8.GetString($messageBuffer.ToArray())
            $messageBuffer.SetLength(0)
            try { $event = ConvertFrom-Json -InputObject $json -ErrorAction Stop }
            catch { Write-Verbose "Ignoring malformed ComfyUI progress event: $_"; continue }
            $eventPrompt = [string]$event.data.prompt_id
            if ($event.type -eq 'progress' -and $OnProgress -and ($eventPrompt -eq $PromptId -or -not $eventPrompt)) {
                & $OnProgress ([int]$event.data.value) ([int]$event.data.max) | Out-Null
            }
            if ($eventPrompt -ne $PromptId) { continue }
            if ($event.type -eq 'execution_error') {
                $raw = [string]($event.data.exception_message ?? ($event.data | ConvertTo-Json -Depth 20 -Compress))
                $formatted = Format-IUKComfyError -RawError $raw -BackendFamily $BackendFamily
                throw "[$($formatted.Category)] $($formatted.Message)"
            }
            if ($event.type -eq 'execution_interrupted') { throw "ComfyUI interrupted prompt '$PromptId'." }
            if ($event.type -eq 'execution_success' -or ($event.type -eq 'executing' -and $null -eq $event.data.node)) {
                $nextHistoryCheck = [DateTime]::MinValue
            }
        }
        $detail = if ($historyError) { " Last history request failed: $historyError" }
        throw "ComfyUI prompt '$PromptId' timed out waiting for history.$detail"
    } finally {
        $messageBuffer.Dispose()
    }
}

function Invoke-IUKComfyUIWorkflow {
    param(
        [string]$InputPath,
        [string]$OutputPath,
        [string]$ApiUrl,
        [string]$InstanceName,
        [string]$PresetName,
        [string]$WorkflowPath,
        [string]$WorkflowMapPath,
        [hashtable]$WorkflowParams = @{},
        [string]$LogPath,
        [string]$Root = $PSScriptRoot,
        [scriptblock]$OnProgress,
        [scriptblock]$ShouldCancel,
        [switch]$DryRun,
        [string]$ManifestPath,
        [switch]$ContinueOnError
    )
    . (Join-Path $PSScriptRoot 'ConfigHelpers.ps1')
    $isManifestMode = [bool]$ManifestPath
    if ($isManifestMode) {
        $ManifestPath = Resolve-IUKFilePath $ManifestPath
        $manifestEntries = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 -ErrorAction Stop |
            ConvertFrom-Json -NoEnumerate -ErrorAction Stop
        if ($null -ne $manifestEntries -and $manifestEntries -isnot [array]) {
            throw 'ComfyUI manifest must be a JSON array.'
        }
        if ($null -eq $manifestEntries -or $manifestEntries.Count -eq 0) {
            throw 'ComfyUI manifest contains no jobs.'
        }

        $jobs = @(foreach ($entry in $manifestEntries) {
            if ([string]::IsNullOrWhiteSpace($entry.input) -or [string]::IsNullOrWhiteSpace($entry.output)) {
                throw 'Each ComfyUI manifest job must specify an input and output path.'
            }
            $source = Resolve-IUKFilePath $entry.input
            $dest = Resolve-IUKFilePath $entry.output
            if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
                throw "ComfyUI manifest input file does not exist: $source"
            }
            if ($dest -eq $source) { throw "Output must not replace the input image: $dest" }
            @{ id = [string]$entry.id; input = $source; output = $dest }
        })
        Assert-IUKImageDestinations $jobs ($jobs | ForEach-Object { [IO.FileInfo]::new($_.input) })
        $inputLabel = $ManifestPath
        $outputLabel = "$($jobs.Count) manifest destinations"
    } else {
        if (-not $InputPath) { throw 'InputPath is required when no ComfyUI manifest is provided.' }
        $exts = @('.png', '.jpg', '.jpeg', '.webp', '.bmp', '.tif', '.tiff')
        $inputs = Get-IUKImageInputs $InputPath $exts -RequireSupportedExtension
        $inputItem = $inputs.Item
    }

    # Resolve endpoint & instance configuration
    $resolvedUrl = $ApiUrl
    $endpointSource = 'Explicit API URL'
    $resolvedInstance = ''
    if (-not $resolvedUrl) {
        $allCfg = Get-IUKConfig -Root $Root
        $inst = Get-IUKActiveComfyInstance -LocalCfg $allCfg.Local -InstanceName $InstanceName
        $resolvedUrl = [string]$inst.api_url
        $resolvedInstance = [string]$inst.name
        $endpointSource = $allCfg.LocalSource
    }
    if (-not $resolvedUrl) { $resolvedUrl = 'http://127.0.0.1:8188' }
    $resolvedUrl = $resolvedUrl.TrimEnd('/')
    $endpointUri = $null
    if (-not [Uri]::TryCreate($resolvedUrl, [UriKind]::Absolute, [ref]$endpointUri) -or
        $endpointUri.Scheme -notin 'http','https' -or $endpointUri.Query -or $endpointUri.Fragment) {
        throw "无效的 ComfyUI 地址 / Invalid ComfyUI endpoint: $resolvedUrl. Use an HTTP or HTTPS URL."
    }

    # Resolve preset or explicit workflow/mapping
    $effectiveParams = @{}
    $effectiveWfPath = $WorkflowPath
    $effectiveMapPath = $WorkflowMapPath
    $presetLabel = ''
    $presetPath = ''

    if ($PresetName) {
        $presets = @(Get-IUKComfyPresets -Root $Root)
        $match = @($presets | Where-Object { $_.Id -eq $PresetName -or $_.Name -eq $PresetName }) | Select-Object -First 1
        if (-not $match) { throw "ComfyUI preset not found: $PresetName" }
        $presetLabel = $match.Id
        $presetPath = $match.PresetPath
        if (-not $effectiveWfPath) { $effectiveWfPath = $match.WorkflowPath }
        if (-not $effectiveMapPath) { $effectiveMapPath = $match.WorkflowMapPath }
        if ($match.Defaults) {
            foreach ($dp in $match.Defaults.PSObject.Properties) {
                $effectiveParams[$dp.Name] = $dp.Value
            }
        }
    }
    if ($WorkflowParams) {
        foreach ($k in $WorkflowParams.Keys) { $effectiveParams[$k] = $WorkflowParams[$k] }
    }
    if (-not $effectiveWfPath -or -not (Test-Path -LiteralPath $effectiveWfPath -PathType Leaf)) {
        throw "找不到 ComfyUI 工作流 / Workflow JSON not found: $effectiveWfPath. Provide -ComfyPreset or -ComfyWorkflow."
    }
    $effectiveWfPath = Resolve-IUKFilePath $effectiveWfPath
    if ($effectiveMapPath) { $effectiveMapPath = Resolve-IUKFilePath $effectiveMapPath }
    if ($effectiveMapPath -and -not (Test-Path -LiteralPath $effectiveMapPath -PathType Leaf)) {
        throw "找不到 ComfyUI 参数映射 / Workflow map JSON not found: $effectiveMapPath"
    }

    $wfObj = Get-Content -LiteralPath $effectiveWfPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $mapObj = if ($effectiveMapPath) {
        Get-Content -LiteralPath $effectiveMapPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } else { $null }

    if (-not $isManifestMode) {
        if (-not $OutputPath) {
            $OutputPath = if ($inputItem.PSIsContainer) { Get-IUKSiblingOutputPath $inputItem '_comfyui' }
                          else { Join-Path $inputItem.DirectoryName ($inputItem.BaseName + '_comfyui.png') }
        }
        $OutputPath = Resolve-IUKFilePath $OutputPath
        $isOutputDirectory = $inputItem.PSIsContainer -or (Test-Path -LiteralPath $OutputPath -PathType Container)
        if ($isOutputDirectory -and (Test-Path -LiteralPath $OutputPath -PathType Leaf)) {
            throw "Batch output must be a directory: $OutputPath"
        }
        $jobs = @(foreach ($file in $inputs.Files) {
            $dest = if ($isOutputDirectory) { Join-Path $OutputPath ($file.BaseName + '.png') } else { $OutputPath }
            if ($dest -eq $file.FullName) { throw "Output must not replace the input image: $dest" }
            @{ id = ''; input = $file.FullName; output = $dest }
        })
        Assert-IUKImageDestinations $jobs $inputs.Files
        $inputLabel = $inputItem.FullName
        $outputLabel = $OutputPath
    }

    $preMapped = Apply-IUKComfyWorkflowMapping -WorkflowObj $wfObj -MappingObj $mapObj -ParamValues $effectiveParams -UploadedImageName 'placeholder.png'
    if ($DryRun) {
        $sources = @((Join-Path $Root 'config.json'), $endpointSource)
        if ($presetPath) { $sources += $presetPath }
        $sources += $effectiveWfPath
        if ($null -ne $mapObj) { $sources += $effectiveMapPath }
        Write-IUKDryRunPlan comfyui $sources $inputLabel $outputLabel $jobs @{
            endpoint = $resolvedUrl; endpointSource = $endpointSource; instance = $resolvedInstance
            preset = $presetLabel; workflow = $effectiveWfPath; workflowMap = $effectiveMapPath
            parameters = $effectiveParams; appliedParameters = $preMapped.AppliedParams
            outputNodeId = $preMapped.OutputNodeId
            requests = @('GET /system_stats', 'GET /object_info', 'POST /upload/image', 'WS /ws', 'POST /prompt', 'GET /history/{prompt_id}', 'GET /view')
        }
        return
    }

    $logFile = New-IUKRunLog $Root 'comfyui-run' $LogPath
    $results = [System.Collections.Generic.List[object]]::new()
    $http = [System.Net.Http.HttpClient]::new()
    $http.Timeout = [TimeSpan]::FromSeconds(120)
    $job = $null
    $promptId = ''
    $hadFailure = $false

    try {
        Write-IUKRunLog $logFile 'comfyui' "Endpoint: $resolvedUrl | Workflow: $effectiveWfPath"
        $conn = Test-IUKComfyUIConnection -ApiUrl $resolvedUrl -TimeoutSec 5 -IncludeObjectInfo
        if (-not $conn.Connected) { throw "Cannot connect to ComfyUI at ${resolvedUrl}: $($conn.Error)" }
        $objInfo = $conn.ObjectInfo
        if (-not $objInfo) {
            if ($isManifestMode) { throw "Could not read ComfyUI node metadata at $resolvedUrl." }
            $objInfo = Get-IUKComfyUIObjectInfo -ApiUrl $resolvedUrl -ForceRefresh
        }
        $preflight = Test-IUKComfyWorkflowPreflight -WorkflowObj $preMapped.Workflow -ObjectInfo $objInfo -SystemInfo $conn
        if (-not $preflight.Valid) { throw ($preflight.Errors -join "`n") }
        foreach ($warning in $preflight.Warnings) { Write-IUKRunLog $logFile 'comfyui' $warning 'WARN' }
        foreach ($job in $jobs) {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $dest = $job.output
            $promptId = ''
            try {
                if ($isManifestMode) { Write-Host "[IUK-ITEM-START] $($job.id)" }
                if ($ShouldCancel -and (& $ShouldCancel)) { throw 'ComfyUI task cancelled before upload.' }
                Write-IUKRunLog $logFile 'comfyui' "Processing: $($job.input) -> $dest"

                $uploaded = Send-IUKComfyImage -ApiUrl $resolvedUrl -ImagePath $job.input -Client $http
                $serverImgName = if ($uploaded.subfolder) { "$($uploaded.subfolder)/$($uploaded.name)" } else { [string]$uploaded.name }
                $mapped = Apply-IUKComfyWorkflowMapping -WorkflowObj $wfObj -MappingObj $mapObj -ParamValues $effectiveParams -UploadedImageName $serverImgName

                $clientId = [guid]::NewGuid().ToString('N')
                $wsUrl = (Convert-IUKHttpToWsUrl $resolvedUrl) + "/ws?client_id=$clientId"
                $ws = [System.Net.WebSockets.ClientWebSocket]::new()
                try {
                    $wsCts = [System.Threading.CancellationTokenSource]::new(10000)
                    try {
                        $null = $ws.ConnectAsync([Uri]$wsUrl, $wsCts.Token).GetAwaiter().GetResult()
                    } catch {
                        Write-IUKRunLog $logFile 'comfyui' "Progress socket unavailable; polling history: $_" 'WARN'
                    } finally { $wsCts.Dispose() }

                    $payloadJson = ([ordered]@{
                        prompt = $mapped.Workflow
                        client_id = $clientId
                    }) | ConvertTo-Json -Depth 30
                    $content = [System.Net.Http.StringContent]::new($payloadJson, [Text.Encoding]::UTF8, 'application/json')
                    try {
                        $submitResp = $http.PostAsync("$resolvedUrl/prompt", $content).GetAwaiter().GetResult()
                        try {
                            $submitBody = $submitResp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                            if (-not $submitResp.IsSuccessStatusCode) {
                                $fmt = Format-IUKComfyError -RawError $submitBody -BackendFamily $conn.BackendFamily
                                throw "HTTP $([int]$submitResp.StatusCode) [$($fmt.Category)] $($fmt.Message)"
                            }
                        } finally { $submitResp.Dispose() }
                    } finally { $content.Dispose() }
                    $submitObj = ConvertFrom-Json -InputObject $submitBody -ErrorAction Stop
                    $promptId = [string]$submitObj.prompt_id
                    if (-not $promptId) {
                        $fmt = Format-IUKComfyError -RawError $submitBody -BackendFamily $conn.BackendFamily
                        throw "ComfyUI did not return a prompt ID. [$($fmt.Category)] $($fmt.Message)"
                    }
                    if ($submitObj.node_errors -and @($submitObj.node_errors.PSObject.Properties).Count -gt 0) {
                        Write-IUKRunLog $logFile 'comfyui' ($submitObj.node_errors | ConvertTo-Json -Depth 20 -Compress) 'WARN'
                    }

                    $histEntry = Wait-IUKComfyPromptCompletion `
                        -ApiUrl $resolvedUrl `
                        -PromptId $promptId `
                        -WebSocket $ws `
                        -BackendFamily $conn.BackendFamily `
                        -OnProgress $OnProgress `
                        -ShouldCancel $ShouldCancel

                    $outImgInfo = $null
                    if ($mapped.OutputNodeId) {
                        $outImgInfo = @($histEntry.outputs.($mapped.OutputNodeId).images) | Select-Object -First 1
                        if (-not $outImgInfo) { throw "ComfyUI prompt '$promptId' returned no image for output node '$($mapped.OutputNodeId)'." }
                    } else {
                        foreach ($op in $histEntry.outputs.PSObject.Properties) {
                            if ($op.Value.images -and @($op.Value.images).Count -gt 0) {
                                $outImgInfo = @($op.Value.images)[0]
                                break
                            }
                        }
                    }
                    if (-not $outImgInfo.filename) { throw "ComfyUI completed prompt '$promptId' without a usable output filename." }

                    $fn = [Uri]::EscapeDataString([string]$outImgInfo.filename)
                    $sf = [Uri]::EscapeDataString([string]($outImgInfo.subfolder ?? ''))
                    $tp = [Uri]::EscapeDataString([string]($outImgInfo.type ?? 'output'))
                    $destParent = Split-Path -Parent $dest
                    [void][IO.Directory]::CreateDirectory($destParent)
                    $pending = Join-Path $destParent ('.iuk-comfy-' + [guid]::NewGuid().ToString('N') + '.tmp')
                    $downloadCts = [Threading.CancellationTokenSource]::new($http.Timeout)
                    try {
                        $viewUrl = "$resolvedUrl/view?filename=$fn&subfolder=$sf&type=$tp"
                        $viewResp = $http.GetAsync($viewUrl, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $downloadCts.Token).GetAwaiter().GetResult()
                        try {
                            if (-not $viewResp.IsSuccessStatusCode) {
                                $body = $viewResp.Content.ReadAsStringAsync($downloadCts.Token).GetAwaiter().GetResult()
                                throw "ComfyUI output download failed (HTTP $([int]$viewResp.StatusCode)): $body"
                            }
                            $file = [IO.File]::Open($pending, [IO.FileMode]::CreateNew)
                            try {
                                $null = $viewResp.Content.CopyToAsync($file, $downloadCts.Token).GetAwaiter().GetResult()
                                $length = $viewResp.Content.Headers.ContentLength
                                if ($null -ne $length -and $file.Length -ne $length) { throw "Incomplete ComfyUI download (expected $length bytes, got $($file.Length))." }
                            } finally { $file.Dispose() }
                        } finally { $viewResp.Dispose() }
                        Assert-IUKEncodedImage $pending
                        [IO.File]::Move($pending, $dest, $true)
                    } finally {
                        $downloadCts.Dispose()
                        try { [IO.File]::Delete($pending) }
                        catch { Write-Warning "Could not remove ComfyUI staged output '$pending': $_" }
                    }
                } finally { $ws.Dispose() }

                $sw.Stop()
                $postConn = if (-not $isManifestMode) {
                    Test-IUKComfyUIConnection -ApiUrl $resolvedUrl -TimeoutSec 2 -SkipObjectInfo
                }
                $record = [pscustomobject]@{
                    InputPath = $job.input
                    OutputPath = $dest
                    PromptId = $promptId
                    ApiUrl = $resolvedUrl
                    BackendFamily = $conn.BackendFamily
                    DeviceName = $conn.PrimaryDeviceName
                    ComfyVersion = $conn.ComfyVersion
                    PyTorchVersion = $conn.PyTorchVersion
                    Preset = $presetLabel
                    ElapsedMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                    VramTotalMb = $conn.VramTotalMb
                    VramFreeAfterMb = if ($postConn -and $postConn.Connected) { $postConn.VramFreeMb } else { 0.0 }
                    LogFile = $logFile
                }
                Write-IUKRunLog $logFile 'comfyui' ($record | ConvertTo-Json -Compress)
                [void]$results.Add($record)
                Write-Host "ComfyUI Done [$($conn.BackendFamily) / $($conn.PrimaryDeviceName)]: $dest ($([math]::Round($sw.Elapsed.TotalSeconds, 2))s)" -ForegroundColor Green
                if ($isManifestMode) {
                    Write-Host "[IUK-ITEM-OK] $($job.id)|$([math]::Round($sw.Elapsed.TotalMilliseconds, 1))|$dest"
                }
            } catch {
                if (-not $isManifestMode) { throw }
                $sw.Stop()
                $singleLine = ($_.Exception.Message -replace '\r?\n', ' ').Trim()
                $context = $job.input
                if ($promptId) { $context += " | prompt $promptId" }
                Write-IUKFailureLog $logFile 'comfyui' "$context`n$($_.Exception.Message)"
                Write-Host "[IUK-ITEM-FAIL] $($job.id)|$([math]::Round($sw.Elapsed.TotalMilliseconds, 1))|$singleLine"
                $hadFailure = $true
                if (-not $ContinueOnError) { throw }
            }
        }
    } catch {
        if ($isManifestMode -and $hadFailure) { throw }
        $context = if ($job) { $job.input } else { $effectiveWfPath }
        if ($promptId) { $context += " | prompt $promptId" }
        Write-IUKFailureLog $logFile 'comfyui' "$context`n$($_.Exception.Message)"
        throw "ComfyUI failed for '$context'. Log: $logFile`n$($_.Exception.Message)"
    } finally {
        $http.Dispose()
    }

    return $results.ToArray()
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not $InputPath -and -not $ManifestPath) {
        throw 'InputPath or ManifestPath is required when executing ComfyUI.ps1 directly.'
    }
    $params = @{
        InputPath = $InputPath; OutputPath = $OutputPath; ApiUrl = $ApiUrl; InstanceName = $InstanceName
        PresetName = $PresetName; WorkflowPath = $WorkflowPath; WorkflowMapPath = $WorkflowMapPath
        WorkflowParams = $WorkflowParams; LogPath = $LogPath; DryRun = $DryRun
        ManifestPath = $ManifestPath; ContinueOnError = $ContinueOnError
    }
    if ($DryRun) { Invoke-IUKComfyUIWorkflow @params }
    else { $null = Invoke-IUKComfyUIWorkflow @params }
}
