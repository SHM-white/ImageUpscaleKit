#Requires -Version 7.0
<#
.SYNOPSIS
    离线查看 ImageUpscaleKit 的配置检查报告和五个引擎的执行计划。
.DESCRIPTION
    由用户自行决定何时运行。此脚本只调用 Validate-KitConfig.ps1 -Json
    和 Upscale.ps1 -DryRun。它只读本地配置和输入路径，输出打印到终端。
    示例输出路径只展示在计划中。无需安装后端、启动 Magpie 或连接 ComfyUI。
    -ShowJson 另行打印完整的配置报告和每个执行计划。
.EXAMPLE
    pwsh -NoProfile -File .\examples\Preview-KitDemo.ps1
.EXAMPLE
    .\examples\Preview-KitDemo.ps1 -InputPath '.\input\我的 插画.png' -ShowJson
#>
[CmdletBinding()]
param(
    [string]$InputPath = (Join-Path $PSScriptRoot '预览 样图.png'),
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'output\离线 演示'),
    [switch]$ShowJson
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$inputItem = Get-Item -LiteralPath $InputPath -ErrorAction Stop
$outputRoot = [IO.Path]::GetFullPath($OutputDirectory, (Get-Location).ProviderPath)
$exampleEndpoint = 'http://127.0.0.1:8188'
$scenes = @(
    @{ Id = 'acnet-gan'; Title = 'ACNet 2x 保留线条'; Options = @{ Engine = 'anime4kcpp'; Model = 'acnet-legacy-gan'; Scale = '2'; AcProcessor = 'auto'; ExistingOutput = 'rename' } }
    @{ Id = 'acnet-hdn0'; Title = 'ACNet 2x 降噪对照'; Options = @{ Engine = 'anime4kcpp'; Model = 'acnet-legacy-hdn0'; Scale = '2'; AcProcessor = 'auto'; ExistingOutput = 'rename' } }
    @{ Id = 'realcugan-clean'; Title = 'Real-CUGAN 2x 无降噪'; Options = @{ Engine = 'realcugan'; Model = 'models-se'; Scale = '2'; NoiseLevel = -1; SyncGap = 3 } }
    @{ Id = 'realcugan-denoise'; Title = 'Real-CUGAN 3x 降噪'; Options = @{ Engine = 'realcugan'; Model = 'models-se'; Scale = '3'; NoiseLevel = 3; SyncGap = 3 } }
    @{ Id = 'ncnn-anime'; Title = 'Real-ESRGAN NCNN 4x 动漫'; Options = @{ Engine = 'ncnn'; Model = 'realesrgan-x4plus-anime'; Scale = '4' } }
    @{ Id = 'magpie-lanczos'; Title = 'Magpie Lanczos x2 效果链'; Options = @{ Engine = 'magpie'; MagpiePreset = 'Lanczos x2' } }
    @{ Id = 'comfy-swinir'; Title = 'ComfyUI SwinIR 2x'; Options = @{ Engine = 'comfyui'; ComfyEndpoint = $exampleEndpoint; ComfyPreset = 'swinir_classical_x2' } }
    @{ Id = 'comfy-hat'; Title = 'ComfyUI HAT 4x'; Options = @{ Engine = 'comfyui'; ComfyEndpoint = $exampleEndpoint; ComfyPreset = 'hat_real_x4' } }
    @{ Id = 'comfy-apisr'; Title = 'ComfyUI APISR 2x'; Options = @{ Engine = 'comfyui'; ComfyEndpoint = $exampleEndpoint; ComfyPreset = 'apisr_2x' } }
    @{ Id = 'comfy-usdu'; Title = 'ComfyUI USDU 动漫 2x'; Options = @{ Engine = 'comfyui'; ComfyEndpoint = $exampleEndpoint; ComfyPreset = 'usdu_anime_2x'; ComfyParamsJson = '{"denoise":0.18,"tile_width":384,"tile_height":384}' } }
    @{ Id = 'comfy-supir'; Title = 'ComfyUI SUPIR 低显存预设'; Options = @{ Engine = 'comfyui'; ComfyEndpoint = $exampleEndpoint; ComfyPreset = 'supir_lowvram_12gb'; ComfyParamsJson = '{"steps":24}' } }
)

$validationJson = & (Join-Path $root 'Validate-KitConfig.ps1') -Json
$validationCode = $LASTEXITCODE
$report = ConvertFrom-Json -InputObject $validationJson
Write-Host ("配置校验退出码 {0}，文件 {1} 个，错误 {2} 项，警告 {3} 项。" -f $validationCode, $report.filesChecked.Count, $report.errorCount, $report.warningCount)
if ($report.issues.Count) { $report.issues | Format-Table severity, file, field, message -AutoSize -Wrap | Out-Host }
if ($ShowJson) { $validationJson | Out-Host }

$failed = 0
foreach ($scene in $scenes) {
    $name = if ($inputItem.PSIsContainer) { $scene.Id } else { $scene.Id + '.png' }
    $destination = Join-Path $outputRoot $name
    $options = $scene.Options
    Write-Host ''
    Write-Host $scene.Title
    try {
        $json = & (Join-Path $root 'Upscale.ps1') -InputPath $inputItem.FullName -OutputPath $destination -DryRun @options
        $plan = ConvertFrom-Json -InputObject $json
        [pscustomobject]@{
            引擎 = $plan.engine
            输入 = $plan.inputPath
            预计输出 = $plan.outputPath
            图片数 = $plan.files.Count
            示例结果 = $plan.files[0].output
            后端 = switch ($plan.engine) {
                'comfyui' { $plan.invocation.endpoint }
                'magpie' { $plan.invocation.executableSource }
                default { $plan.invocation.executable }
            }
            本地程序已安装 = if ($plan.invocation.PSObject.Properties['installed']) { $plan.invocation.installed } else { '不探测服务' }
        } | Format-List | Out-Host
        if ($ShowJson) { $json | Out-Host }
    } catch {
        $failed++
        Write-Warning "$($scene.Title) 的预览失败。$($_.Exception.Message)"
    }
}

if ($validationCode -ne 0 -or $failed) { exit 1 }
exit 0
