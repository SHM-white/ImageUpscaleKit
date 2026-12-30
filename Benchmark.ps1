param(
    [string]$TestSetDir = (Join-Path $PSScriptRoot 'tests\benchmark\dataset'),
    [string]$OutputDir = (Join-Path $PSScriptRoot ('temp\benchmark-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))),
    [ValidateSet(2, 4)] [int]$Scale = 2,
    [ValidateSet('anime4kcpp', 'ncnn', 'realcugan', 'magpie', 'comfyui_swinir', 'comfyui_hat', 'comfyui_apisr', 'comfyui_usdu', 'comfyui_supir')]
    [ValidateNotNullOrEmpty()]
    [string[]]$Backends = @('anime4kcpp', 'ncnn', 'realcugan', 'magpie', 'comfyui_swinir', 'comfyui_hat', 'comfyui_apisr', 'comfyui_usdu', 'comfyui_supir'),
    [ValidateSet('auto', 'cpu', 'opencl', 'cuda')] [string]$AcProcessor = 'auto',
    [switch]$IncludeMagpie,
    [string]$ComfyEndpoint = 'http://127.0.0.1:8188',
    [switch]$EnableLpips,
    [string]$CompareWith = '',
    [string]$MdOut = '',
    [string]$JsonOut = ''
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $root 'ConfigHelpers.ps1')
. (Join-Path $root 'src\BenchmarkReport.ps1')
$TestSetDir = Resolve-IUKFilePath $TestSetDir
$OutputDir = Resolve-IUKFilePath $OutputDir
$Backends = @($Backends | Select-Object -Unique)

function Initialize-IUKMetricsTypes {
    if ('ImageUpscaleKit.Metrics.ImageMetricsCalculator' -as [type]) {
        return
    }
    Add-Type -AssemblyName System.Drawing
    $null = [System.Drawing.Bitmap]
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
    $csPath = Join-Path $root 'src\ImageMetrics.cs'
    if (-not (Test-Path -LiteralPath $csPath -PathType Leaf)) {
        throw "ImageMetrics.cs not found: $csPath"
    }
    $source = Get-Content -LiteralPath $csPath -Raw -Encoding UTF8
    Add-Type -ReferencedAssemblies @($refMap.Values) -TypeDefinition $source -Language CSharp
}

Initialize-IUKMetricsTypes
Add-Type -AssemblyName System.Drawing

function Get-IUKImageSize([string]$Path) {
    $stream = [IO.File]::OpenRead($Path)
    try {
        $img = [System.Drawing.Image]::FromStream($stream, $false, $true)
        try { return "$($img.Width)x$($img.Height)" }
        finally { $img.Dispose() }
    } finally { $stream.Dispose() }
}

# Ensure test dataset exists
$manifestPath = Join-Path $TestSetDir 'dataset_manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    $null = & (Join-Path $root 'tests\benchmark\Generate-TestSet.ps1') -OutputDir $TestSetDir
}
$dataset = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$items = @($dataset.items)
if (-not $dataset.items) { throw "Benchmark dataset has no items: $manifestPath" }

$cfg = Get-Content -LiteralPath (Join-Path $root 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json

# Hardware probe
$gpus = @()
try {
    $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
        "$($_.Name) (Driver $($_.DriverVersion))"
    })
} catch {}
$gpuSummary = if ($gpus.Count -gt 0) { $gpus -join '; ' } else { 'Unknown GPU' }

# Optional ComfyUI probe
$hasComfyModule = Test-Path -LiteralPath (Join-Path $root 'ComfyUI.ps1') -PathType Leaf
$comfyConn = $null
if ($hasComfyModule -and @($Backends | Where-Object { $_ -like 'comfyui_*' }).Count -gt 0) {
    . (Join-Path $root 'ComfyUI.ps1')
    $comfyConn = Test-IUKComfyUIConnection -ApiUrl $ComfyEndpoint -TimeoutSec 2 -IncludeObjectInfo
}

# Optional LPIPS probe (never blocks if absent)
$lpipsAvailable = $false
if ($EnableLpips) {
    try {
        $pyCheck = & python -c "import lpips; print('OK')" 2>$null
        if ($LASTEXITCODE -eq 0 -and "$pyCheck" -match 'OK') { $lpipsAvailable = $true }
    } catch {}
}

$records = [System.Collections.Generic.List[object]]::new()
$backendSummaries = [System.Collections.Generic.List[object]]::new()
$comparisonMap = [ordered]@{}
$sourcePaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$sampleOutputs = @{}
$outputNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$lrKey = 'lr_x{0}_path' -f $Scale
foreach ($it in $items) {
    if ($it.file -isnot [string] -or -not $it.file -or $it.file.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $it.file -in '.','..' -or
        $sampleOutputs.ContainsKey($it.file)) { throw "Invalid or duplicate benchmark sample name in '${manifestPath}': $($it.file)" }
    $name = if ([IO.Path]::GetExtension($it.file) -ieq '.png') { $it.file } else { "$($it.file).png" }
    if (-not $outputNames.Add($name)) { throw "Multiple benchmark samples would use the output name '$name'." }
    $sampleOutputs[$it.file] = $name
    foreach ($key in 'hr_path', $lrKey) {
        if (-not $it.$key) { throw "Missing $key for '$($it.file)' in $manifestPath" }
        $it.$key = Resolve-IUKFilePath ([string]$it.$key) $TestSetDir
        [void]$sourcePaths.Add($it.$key)
    }
    $comparisonMap[$it.file] = [ordered]@{
        name = "$($it.category) ($($it.file))"
        category = [string]$it.category
        focus = [string]$it.focus
        hr_path = [string]$it.hr_path
        lr_path = $it.$lrKey
        results = [System.Collections.Generic.List[object]]::new()
    }
}

$workStage = Join-Path $root ('temp\bench-stage-' + [guid]::NewGuid().ToString('N'))
$workCreated = $false

try {
    Initialize-IUKJobDirectory $workStage
    $workCreated = $true
    [void][IO.Directory]::CreateDirectory($OutputDir)
    foreach ($backend in $Backends) {
        $available = $true
        $skipReason = ''
        $modelLabel = ''
        $workflowVersion = 'N/A'
        $deviceLabel = $gpuSummary
        $vramPeak = 'N/A'
        $comfyPresetId = ''
        $comfyParams = @{}

        switch ($backend) {
            'anime4kcpp' {
                $acExe = Resolve-IUKFilePath ([string]($cfg.anime4kcpp.backend_path ?? 'bin\anime4kcpp\ac_cli.exe')) $root
                $modelLabel = [string]$cfg.anime4kcpp.model
                $deviceLabel = "$AcProcessor / Device $([int]$cfg.anime4kcpp.device) ($gpuSummary)"
                if ($Scale -ne 2) {
                    $available = $false; $skipReason = "Anime4KCPP 仅支持 2x 输出，当前评测倍率为 ${Scale}x。"
                } elseif (-not (Test-Path -LiteralPath $acExe -PathType Leaf)) {
                    $available = $false; $skipReason = "Anime4KCPP 未安装 ($acExe)。"
                }
            }
            'ncnn' {
                $nExe = Resolve-IUKFilePath ([string]$cfg.ncnn.backend_path) $root
                $modelLabel = [string]$cfg.ncnn.model
                if ($Scale -eq 2 -and $modelLabel -in 'realesrgan-x4plus-anime','realesrgan-x4plus','realesrnet-x4plus') { $modelLabel = 'realesr-animevideov3' }
                $modelStem = if ($modelLabel -eq 'realesr-animevideov3') { "$modelLabel-x$Scale" } else { $modelLabel }
                $mDir = Resolve-IUKFilePath ([string]$cfg.ncnn.model_dir) $root
                $deviceLabel = "Vulkan ($gpuSummary)"
                if (-not (Test-Path -LiteralPath $nExe -PathType Leaf)) {
                    $available = $false; $skipReason = "Real-ESRGAN NCNN 未安装 ($nExe)。"
                } elseif (-not (Test-Path -LiteralPath (Join-Path $mDir "$modelStem.param") -PathType Leaf) -or -not (Test-Path -LiteralPath (Join-Path $mDir "$modelStem.bin") -PathType Leaf)) {
                    $available = $false; $skipReason = "NCNN 模型缺失: $modelStem"
                }
            }
            'realcugan' {
                $rcExe = Join-Path $root 'bin\realcugan\realcugan-ncnn-vulkan.exe'
                $modelLabel = 'models-se (no-denoise)'
                $deviceLabel = "Vulkan ($gpuSummary)"
                if (-not (Test-Path -LiteralPath $rcExe -PathType Leaf)) {
                    $available = $false; $skipReason = "Real-CUGAN 未安装 ($rcExe)。"
                } elseif (-not (Test-Path -LiteralPath (Join-Path $root 'bin\realcugan\models-se') -PathType Container)) {
                    $available = $false; $skipReason = 'Real-CUGAN 缺少 models-se 模型目录。'
                }
            }
            'magpie' {
                $mExe = Resolve-IUKFilePath ([string]$cfg.magpie.exe_path) $root
                $modelLabel = "Magpie $($cfg.magpie.family)/$($cfg.magpie.mode)"
                if (-not $IncludeMagpie) {
                    $available = $false; $skipReason = '未传入 -IncludeMagpie（无人值守模式默认跳过需桌面捕获的 Magpie）。'
                } elseif (-not (Test-Path -LiteralPath $mExe -PathType Leaf)) {
                    $available = $false; $skipReason = "Magpie 未安装 ($mExe)。"
                }
            }
            { $_ -like 'comfyui_*' } {
                $comfyPresetId = switch ($backend) {
                    'comfyui_swinir' { if ($Scale -eq 4) { 'swinir_real_x4' } else { 'swinir_classical_x2' } }
                    'comfyui_hat' { 'hat_sr_x4' }
                    'comfyui_apisr' { "apisr_${Scale}x" }
                    'comfyui_usdu' { 'usdu_fidelity' }
                    'comfyui_supir' { 'supir_lowvram_12gb' }
                }
                $modelLabel = $comfyPresetId
                $workflowVersion = 'API-v1'
                if ($backend -eq 'comfyui_usdu') { $comfyParams.upscale_by = $Scale }
                if ($backend -eq 'comfyui_supir') { $comfyParams.scale_by = $Scale }
                if ($backend -eq 'comfyui_hat' -and $Scale -ne 4) {
                    $available = $false; $skipReason = '内置 HAT 预设为 4x，请用 -Scale 4。'
                } elseif (-not $hasComfyModule) {
                    $available = $false; $skipReason = 'ComfyUI 适配模块 (ComfyUI.ps1) 未安装于当前分支。'
                } elseif (-not $comfyConn -or -not $comfyConn.Connected) {
                    $available = $false; $skipReason = "无法连接 ComfyUI ($ComfyEndpoint): $($comfyConn.Error)"
                } else {
                    $deviceLabel = "$($comfyConn.BackendFamily) / $($comfyConn.PrimaryDeviceName)"
                    $presets = @(Get-IUKComfyPresets -Root $root)
                    $pMatch = @($presets | Where-Object { $_.Id -eq $comfyPresetId }) | Select-Object -First 1
                    if (-not $pMatch) {
                        $available = $false; $skipReason = "未找到工作流预设: $comfyPresetId"
                    } else { try {
                        $wfObj = Get-Content -LiteralPath $pMatch.WorkflowPath -Raw -Encoding UTF8 | ConvertFrom-Json
                        $mapObj = Get-Content -LiteralPath $pMatch.WorkflowMapPath -Raw -Encoding UTF8 | ConvertFrom-Json
                        $defParams = @{}
                        if ($pMatch.Defaults) {
                            foreach ($dp in $pMatch.Defaults.PSObject.Properties) { $defParams[$dp.Name] = $dp.Value }
                        }
                        foreach ($key in $comfyParams.Keys) { $defParams[$key] = $comfyParams[$key] }
                        $pre = Apply-IUKComfyWorkflowMapping -WorkflowObj $wfObj -MappingObj $mapObj -ParamValues $defParams -UploadedImageName 'probe.png'
                        $pf = Test-IUKComfyWorkflowPreflight -WorkflowObj $pre.Workflow -ObjectInfo $comfyConn.ObjectInfo -SystemInfo $comfyConn
                        if (-not $pf.Valid) {
                            $available = $false; $skipReason = ($pf.Errors -join '; ')
                        }
                    } catch { $available = $false; $skipReason = "工作流 $comfyPresetId 无法预检: $_" } }
                }
            }
        }

        if (-not $available) {
            Write-Host "SKIP [$backend]: $skipReason" -ForegroundColor Yellow
            [void]$backendSummaries.Add([pscustomobject]@{
                Backend = $backend; Model = $modelLabel; Status = 'Skipped'; SkipReason = $skipReason
                Device = $deviceLabel; ColdStartMs = 'N/A'; WarmAvgMs = 'N/A'
                AvgPsnrY = 'N/A'; AvgPsnrRgb = 'N/A'; AvgSsimY = 'N/A'
            })
            [void]$records.Add([pscustomobject]@{
                Backend = $backend; Model = $modelLabel; WorkflowVersion = $workflowVersion; Device = $deviceLabel
                Category = 'ALL'; ImageFile = ''; InputResolution = ''; OutputResolution = ''
                ColdStartMs = 'N/A'; ColdStartError = ''; ColdStartLog = ''; ElapsedMs = ''; VramPeakMb = 'N/A'; AlignmentPolicy = ''; ExactSizeMatch = ''
                PsnrY = ''; PsnrRgb = ''; SsimY = ''; Lpips = 'N/A'; Status = 'Skipped'; Error = $skipReason; LogFile = ''
            })
            continue
        }

        $backendOutDir = Join-Path $OutputDir $backend
        $entryScript = Join-Path $root 'Upscale.ps1'

        $runSingleItem = {
            param($ItemObj, [string]$OutFilePath, [string]$AttemptLog)
            $parameters = @{ InputPath = [string]$ItemObj.$lrKey; OutputPath = $OutFilePath; LogPath = $AttemptLog; Engine = $backend }
            switch ($backend) {
                'anime4kcpp' {
                    $parameters.Scale = '2'
                    $parameters.AcProcessor = $AcProcessor
                    $parameters.ExistingOutput = 'error'
                }
                'ncnn' {
                    $parameters.Model = $modelLabel
                    $parameters.Scale = [string]$Scale
                    $parameters.Format = 'png'
                }
                'realcugan' {
                    $parameters.Model = 'models-se'
                    $parameters.Scale = [string]$Scale
                    $parameters.NoiseLevel = -1
                }
                'magpie' { $parameters.Scale = [string]$Scale }
                default {
                    $parameters.Engine = 'comfyui'
                    $parameters.ComfyEndpoint = $ComfyEndpoint
                    $parameters.ComfyPreset = $comfyPresetId
                    $parameters.ComfyParams = $comfyParams
                }
            }
            & $entryScript @parameters | Out-Null
            Assert-IUKEncodedImage $OutFilePath
        }

        $coldOut = Join-Path $workStage "$($backend)_cold.png"
        $coldLog = New-IUKRunLog $OutputDir "bench-$backend-cold"
        $coldMs = 'N/A'
        $coldError = ''
        $coldSw = [Diagnostics.Stopwatch]::StartNew()
        try {
            & $runSingleItem $items[0] $coldOut $coldLog
            $coldMs = [math]::Round($coldSw.Elapsed.TotalMilliseconds, 1)
        } catch {
            $coldError = $_.Exception.Message
            Write-IUKFailureLog $coldLog 'benchmark' $coldError
            Write-Warning "Cold-start attempt failed for $backend. Log: $coldLog"
        } finally {
            $coldSw.Stop()
        }

        $warmTimes = [System.Collections.Generic.List[double]]::new()
        $psnrYs = [System.Collections.Generic.List[double]]::new()
        $psnrRgbs = [System.Collections.Generic.List[double]]::new()
        $ssimYs = [System.Collections.Generic.List[double]]::new()

        foreach ($it in $items) {
            $lrPath = [string]$it.$lrKey
            $destOut = Join-Path $backendOutDir $sampleOutputs[$it.file]
            $attemptOut = Join-Path $workStage ([guid]::NewGuid().ToString('N') + '.png')
            $itemLog = New-IUKRunLog $OutputDir "bench-$backend"
            $inRes = ''
            $sw = [Diagnostics.Stopwatch]::new()
            try {
                if ($sourcePaths.Contains($destOut)) { throw "Benchmark output would replace a dataset image: $destOut" }
                $inRes = Get-IUKImageSize $lrPath
                $sw.Start()
                & $runSingleItem $it $attemptOut $itemLog
                $sw.Stop()
                $elapsedMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                $outRes = Get-IUKImageSize $attemptOut
                $m = [ImageUpscaleKit.Metrics.ImageMetricsCalculator]::CompareFiles([string]$it.hr_path, $attemptOut)
                if (-not $m.ExactSizeMatch) {
                    $alignment = "输出 $($m.TestWidth)x$($m.TestHeight)，参考 $($m.RefWidth)x$($m.RefHeight)。指标按 $($m.AlignmentPolicy) 计算。"
                    Write-IUKRunLog $itemLog 'benchmark' $alignment 'WARN'
                }
                Publish-IUKImageFile $attemptOut $destOut

                $pyVal = if ([double]::IsPositiveInfinity($m.PsnrY)) { 99.99 } else { [math]::Round($m.PsnrY, 3) }
                $prVal = if ([double]::IsPositiveInfinity($m.PsnrRgb)) { 99.99 } else { [math]::Round($m.PsnrRgb, 3) }
                $ssVal = [math]::Round($m.SsimY, 4)

                [void]$warmTimes.Add($elapsedMs)
                [void]$psnrYs.Add($pyVal)
                [void]$psnrRgbs.Add($prVal)
                [void]$ssimYs.Add($ssVal)

                [void]$records.Add([pscustomobject]@{
                    Backend = $backend; Model = $modelLabel; WorkflowVersion = $workflowVersion; Device = $deviceLabel
                    Category = [string]$it.category; ImageFile = [string]$it.file
                    InputResolution = $inRes; OutputResolution = $outRes
                    ColdStartMs = $coldMs; ColdStartError = $coldError; ColdStartLog = $coldLog; ElapsedMs = $elapsedMs; VramPeakMb = $vramPeak
                    AlignmentPolicy = $m.AlignmentPolicy; ExactSizeMatch = $m.ExactSizeMatch
                    PsnrY = $pyVal; PsnrRgb = $prVal; SsimY = $ssVal
                    Lpips = $(if ($lpipsAvailable) { 'enabled_pending' } else { 'N/A' })
                    Status = 'Success'; Error = ''; LogFile = $itemLog
                })

                [void]$comparisonMap[$it.file].results.Add([pscustomobject]@{
                    backend = $backend
                    label = "$backend ($modelLabel)"
                    model = $modelLabel
                    file_path = $destOut
                    elapsed_ms = $elapsedMs
                    psnr_y = $pyVal
                    ssim_y = $ssVal
                })
            } catch {
                $sw.Stop()
                $errMsg = $_.Exception.Message
                Write-IUKFailureLog $itemLog 'benchmark' $errMsg
                [void]$records.Add([pscustomobject]@{
                    Backend = $backend; Model = $modelLabel; WorkflowVersion = $workflowVersion; Device = $deviceLabel
                    Category = [string]$it.category; ImageFile = [string]$it.file
                    InputResolution = $inRes; OutputResolution = ''
                    ColdStartMs = $coldMs; ColdStartError = $coldError; ColdStartLog = $coldLog; ElapsedMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 1); VramPeakMb = $vramPeak
                    AlignmentPolicy = ''; ExactSizeMatch = ''
                    PsnrY = ''; PsnrRgb = ''; SsimY = ''; Lpips = 'N/A'
                    Status = 'Failed'; Error = $errMsg; LogFile = $itemLog
                })
            } finally {
                try { [IO.File]::Delete($attemptOut) }
                catch { Write-Warning "Could not remove benchmark staging file '$attemptOut': $_" }
            }
        }

        if ($warmTimes.Count -gt 0) {
            [void]$backendSummaries.Add([pscustomobject]@{
                Backend = $backend; Model = $modelLabel; Status = "Success ($($warmTimes.Count)/$($items.Count))"
                SkipReason = ''; Device = $deviceLabel
                ColdStartMs = $coldMs
                ColdStartLog = $coldLog; ColdStartError = $coldError
                WarmAvgMs = [math]::Round(($warmTimes | Measure-Object -Average).Average, 1)
                AvgPsnrY = [math]::Round(($psnrYs | Measure-Object -Average).Average, 3)
                AvgPsnrRgb = [math]::Round(($psnrRgbs | Measure-Object -Average).Average, 3)
                AvgSsimY = [math]::Round(($ssimYs | Measure-Object -Average).Average, 4)
            })
        } else {
            [void]$backendSummaries.Add([pscustomobject]@{
                Backend = $backend; Model = $modelLabel; Status = 'Failed'; SkipReason = '全部测试图均执行失败'
                Device = $deviceLabel; ColdStartMs = $coldMs; ColdStartLog = $coldLog; ColdStartError = $coldError; WarmAvgMs = 'N/A'
                AvgPsnrY = 'N/A'; AvgPsnrRgb = 'N/A'; AvgSsimY = 'N/A'
            })
        }
    }
} finally {
    if ($workCreated) { Remove-IUKJobDirectory $root $workStage 'bench-stage' }
}

# Export CSV
$csvPath = Join-Path $OutputDir 'benchmark_results.csv'
$records | Export-Csv -LiteralPath $csvPath -Encoding utf8NoBOM

# Export comparison_manifest.json for ImageComparator.ps1
$compManifestPath = Join-Path $OutputDir 'comparison_manifest.json'
([pscustomobject]@{
    generated_at = (Get-Date).ToString('o')
    scale = $Scale
    gpu = $gpuSummary
    items = @($comparisonMap.Values)
}) | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $compManifestPath -Encoding utf8NoBOM

# Export Markdown Report
$mdPath = Join-Path $OutputDir 'benchmark_report.md'
$md = [System.Collections.Generic.List[string]]::new()
[void]$md.Add("# ImageUpscaleKit 超分性能与画质基准评测报告")
[void]$md.Add("")
[void]$md.Add("- **评测时间**：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
[void]$md.Add("- **目标倍率**：${Scale}x")
[void]$md.Add("- **本机 GPU**：$gpuSummary")
[void]$md.Add('- **色彩空间与对齐策略**：`sRGB_BT601_Y`；尺寸精确匹配时直接计算，否则先 `HighQualityBicubic` 对齐至参考原图 (`bicubic_aligned_to_hr`)。')
[void]$md.Add('- **零误差**：C# 将相应通道的 PSNR 记为正无穷，报告保留 99.99 dB 的数值约定。')
[void]$md.Add("")
[void]$md.Add("## 一、后端总览（冷启动与连续推理分离）")
[void]$md.Add("")
[void]$md.Add("| 后端 | 模型/预设 | 状态 | 冷启动 (ms) | 连续均值 (ms) | 平均 PSNR_Y (dB) | 平均 PSNR_RGB (dB) | 平均 SSIM_Y | 设备 / 跳过原因 |")
[void]$md.Add("|---|---|---|---:|---:|---:|---:|---:|---|")
foreach ($s in $backendSummaries) {
    $note = if ($s.SkipReason) { $s.SkipReason } else { $s.Device }
    if ($s.ColdStartError) { $note += "。冷启动失败，见 $($s.ColdStartLog)" }
    $note = $note -replace '\|', '\|' -replace '\r\n|\n|\r', ' '
    [void]$md.Add("| $($s.Backend) | $($s.Model) | $($s.Status) | $($s.ColdStartMs) | $($s.WarmAvgMs) | $($s.AvgPsnrY) | $($s.AvgPsnrRgb) | $($s.AvgSsimY) | $note |")
}
if ($MdOut -and -not $CompareWith) {
    $exportMarkdown = $md -join [Environment]::NewLine
}
[void]$md.Add("")
[void]$md.Add("## 二、各类别画质与耗时明细")
[void]$md.Add("")
[void]$md.Add("| 类别 | 图片 | 后端 | 输入->输出 | 耗时 (ms) | PSNR_Y | SSIM_Y | 对齐策略 | 状态 |")
[void]$md.Add("|---|---|---|---|---:|---:|---:|---|---|")
foreach ($r in ($records | Where-Object { $_.Status -ne 'Skipped' })) {
    [void]$md.Add("| $($r.Category) | $($r.ImageFile) | $($r.Backend) | $($r.InputResolution)->$($r.OutputResolution) | $($r.ElapsedMs) | $($r.PsnrY) | $($r.SsimY) | $($r.AlignmentPolicy) | $($r.Status) |")
}
[void]$md.Add("")
$quotedManifestPath = $compManifestPath.Replace("'", "''")
[void]$md.Add(('> **评测提示** PSNR / SSIM 衡量像素级保真度。评估 Ultimate SD Upscale、SUPIR 等精修方案时，可打开对比器，使用 ROI 查看五官和纹理。命令为 `pwsh -NoProfile -STA -File .\ImageComparator.ps1 -ManifestPath ''{0}''`。' -f $quotedManifestPath))
$md | Set-Content -LiteralPath $mdPath -Encoding utf8NoBOM

$htmlPath = Join-Path $OutputDir 'benchmark_report.html'
$null = Export-IUKBenchmarkHtmlReport -BackendSummaries $backendSummaries.ToArray() -Records $records.ToArray() -OutputPath $htmlPath -Scale $Scale -GpuSummary $gpuSummary -GeneratedAt (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -ComparisonManifestPath $compManifestPath

if ($CompareWith -or $MdOut) {
    $markdownEncoding = [System.Text.UTF8Encoding]::new($false)
}
if ($CompareWith) {
    $baselinePath = Resolve-IUKFilePath $CompareWith
    if (-not (Test-Path -LiteralPath $baselinePath -PathType Leaf)) {
        throw "Benchmark baseline file not found: $baselinePath"
    }
    . (Join-Path $root 'src\BenchmarkDiff.ps1')

    # The results CSV has one row per image. The diff uses one row per backend and scale.
    $summarizeRows = {
        param([object[]]$Rows)

        if ($Rows.Count -eq 0 -or $Rows[0].PSObject.Properties['WarmAvgMs']) {
            return $Rows
        }

        $successfulRows = $Rows | Where-Object { $_.Status -notin 'Failed', 'Skipped' }
        foreach ($group in ($successfulRows | Group-Object -Property Backend, Scale)) {
            $first = $group.Group[0]
            $rowScale = Get-IUKBenchmarkValue $first 'Scale'
            [pscustomobject]@{
                Backend = $first.Backend
                Scale = if ($rowScale) { $rowScale } else { $Scale }
                WarmAvgMs = ($group.Group | ForEach-Object { ConvertTo-IUKNullableDouble $_.ElapsedMs } | Measure-Object -Average).Average
                AvgPsnrY = ($group.Group | ForEach-Object { ConvertTo-IUKNullableDouble $_.PsnrY } | Measure-Object -Average).Average
            }
        }
    }

    $baselineRows = @(& $summarizeRows @(Import-Csv -LiteralPath $baselinePath))
    $candidateRows = @(& $summarizeRows $records.ToArray())
    $diff = Compare-IUKBenchmarkRuns -BaselineRows $baselineRows -CandidateRows $candidateRows
    $exportMarkdown = Format-IUKBenchmarkDiffMarkdown -Diff $diff
    $diffPath = Join-Path $OutputDir 'benchmark_diff.md'
    [System.IO.File]::WriteAllText($diffPath, $exportMarkdown, $markdownEncoding)
    Write-Host "Benchmark diff: Improved $($diff.ImprovedCount) | Regressed $($diff.RegressedCount) | Markdown: $diffPath"
}

if ($MdOut) {
    $markdownOutputPath = Resolve-IUKFilePath $MdOut
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($markdownOutputPath))
    [System.IO.File]::WriteAllText($markdownOutputPath, $exportMarkdown, $markdownEncoding)
}

if ($JsonOut) {
    $jsonOutputPath = Resolve-IUKFilePath $JsonOut
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($jsonOutputPath))
    $jsonPayload = [ordered]@{
        scale = $Scale
        outputDir = $OutputDir
        reportPath = $mdPath
        htmlPath = $htmlPath
        comparisonManifestPath = $compManifestPath
        backendSummaries = @($backendSummaries.ToArray())
        records = @($records.ToArray())
        diff = $(if ($CompareWith) { $diff } else { $null })
    }
    $jsonText = $jsonPayload | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($jsonOutputPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
}

Write-Host "Benchmark finished. Report: $mdPath | HTML: $htmlPath" -ForegroundColor Green
return [pscustomobject]@{
    OutputDir = $OutputDir
    CsvPath = $csvPath
    ReportPath = $mdPath
    HtmlReportPath = $htmlPath
    ComparisonManifestPath = $compManifestPath
    BackendSummaries = $backendSummaries.ToArray()
    Records = $records.ToArray()
}
