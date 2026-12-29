#Requires -Version 7.0

if (-not (Get-Command -Name Test-IUKConfigObject -CommandType Function -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'ConfigValidator.ps1')
}

function Assert-IUKPresetConfig {
    param(
        [string]$Name,
        [AllowNull()][object]$Config
    )

    if ($null -eq $Config) {
        throw "Preset '$Name' requires a config object."
    }

    $validation = Test-IUKConfigObject -Config $Config
    if (-not $validation.Ok) {
        throw "Invalid config for preset '$Name': $($validation.Errors -join ' ')"
    }
}

function Get-IUKBuiltInPresets {
    $presets = [ordered]@{
        'anime-fast' = [pscustomobject]@{
            Name = 'anime-fast'
            Description = 'Fast anime upscaling with Anime4KCPP and automatic processor selection.'
            Config = [ordered]@{
                engine = 'anime4kcpp'
                output_suffix = '_anime_fast'
                anime4kcpp = [ordered]@{
                    backend_path = 'tools/Anime4KCPP/Anime4KCPP_CLI.exe'
                    processor = 'auto'
                    device = 0
                    existing_output = 'rename'
                    batch_size = 2
                }
            }
        }
        'anime-quality' = [pscustomobject]@{
            Name = 'anime-quality'
            Description = 'Quality-focused 2x anime upscaling with Real-CUGAN NCNN.'
            Config = [ordered]@{
                engine = 'realcugan'
                output_suffix = '_anime_quality'
                ncnn = [ordered]@{
                    backend_path = 'tools/realcugan-ncnn-vulkan/realcugan-ncnn-vulkan.exe'
                    model_dir = 'tools/realcugan-ncnn-vulkan/models-se'
                    scale = 2
                    tile = 0
                    format = 'png'
                    threads = '2:2:2'
                }
            }
        }
        'photo-4x' = [pscustomobject]@{
            Name = 'photo-4x'
            Description = '4x photo upscaling with NCNN and 512-pixel tiles.'
            Config = [ordered]@{
                engine = 'ncnn'
                output_suffix = '_photo_4x'
                ncnn = [ordered]@{
                    backend_path = 'tools/realesrgan-ncnn-vulkan/realesrgan-ncnn-vulkan.exe'
                    model_dir = 'tools/realesrgan-ncnn-vulkan/models'
                    scale = 4
                    tile = 512
                    format = 'png'
                    threads = '2:2:2'
                }
            }
        }
        'comfyui-xpu' = [pscustomobject]@{
            Name = 'comfyui-xpu'
            Description = '2x PNG upscaling with ComfyUI on XPU.'
            Config = [ordered]@{
                engine = 'comfyui'
                output_suffix = '_comfy_xpu'
                ncnn = [ordered]@{
                    backend_path = 'tools/realesrgan-ncnn-vulkan/realesrgan-ncnn-vulkan.exe'
                    model_dir = 'tools/realesrgan-ncnn-vulkan/models'
                    scale = 2
                    tile = 0
                    format = 'png'
                    threads = '2:2:2'
                }
            }
        }
    }

    foreach ($preset in $presets.Values) {
        Assert-IUKPresetConfig -Name $preset.Name -Config $preset.Config
    }

    return $presets
}

function Read-IUKCustomPresets {
    param([string]$StorePath)

    $presets = [ordered]@{}
    if (-not (Test-Path -LiteralPath $StorePath -ErrorAction Stop)) {
        return $presets
    }

    $storedPresets = Get-Content -LiteralPath $StorePath -Raw -ErrorAction Stop |
        ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    if ($storedPresets -isnot [System.Collections.IDictionary]) {
        throw "Preset store '$StorePath' must contain a JSON object."
    }

    foreach ($entry in $storedPresets.GetEnumerator()) {
        $name = [string]$entry.Key
        if ($name -cnotmatch '\A[A-Za-z0-9_-]+\z' -or $presets.Contains($name)) {
            throw "Preset store '$StorePath' contains an invalid or duplicate name '$name'."
        }

        $preset = $entry.Value
        if ($preset -isnot [System.Collections.IDictionary]) {
            throw "Preset '$name' in store '$StorePath' must be a JSON object."
        }

        Assert-IUKPresetConfig -Name $name -Config $preset['Config']
        $presets[$name] = [pscustomobject]@{
            Name = $name
            Description = [string]$preset['Description']
            Config = $preset['Config']
        }
    }

    return $presets
}

function Write-IUKCustomPresets {
    param(
        [string]$StorePath,
        [System.Collections.IDictionary]$Presets
    )

    $json = ConvertTo-Json -InputObject $Presets -Depth 100 -WarningAction Stop -ErrorAction Stop
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StorePath)
    $tempPath = Join-Path (Split-Path -Parent $destination) ([IO.Path]::GetRandomFileName())

    try {
        Set-Content -LiteralPath $tempPath -Value $json -Encoding utf8 -ErrorAction Stop
        Move-Item -LiteralPath $tempPath -Destination $destination -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $tempPath -PathType Leaf) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-IUKPresetStore {
    param([string]$StorePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'presets.json'))

    $presets = Get-IUKBuiltInPresets
    $customPresets = Read-IUKCustomPresets -StorePath $StorePath
    foreach ($entry in $customPresets.GetEnumerator()) {
        $presets[[string]$entry.Key] = $entry.Value
    }

    return $presets
}

function Get-IUKPresetByName {
    param(
        [string]$StorePath,
        [string]$Name
    )

    $presets = Get-IUKPresetStore -StorePath $StorePath
    if (-not $presets.Contains($Name)) {
        throw "Preset '$Name' was not found."
    }

    return $presets[$Name]
}

function Save-IUKPreset {
    param(
        [string]$StorePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'presets.json'),
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][object]$Config,
        [string]$Description = ''
    )

    if ($Name -cnotmatch '\A[A-Za-z0-9_-]+\z') {
        throw 'Preset names may contain only ASCII letters, digits, underscores, and hyphens.'
    }

    Assert-IUKPresetConfig -Name $Name -Config $Config
    $presets = Read-IUKCustomPresets -StorePath $StorePath
    $preset = [pscustomobject]@{
        Name = $Name
        Description = $Description
        Config = $Config
    }

    $presets[$Name] = $preset
    Write-IUKCustomPresets -StorePath $StorePath -Presets $presets
    return $preset
}

function Remove-IUKPreset {
    param(
        [string]$StorePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'presets.json'),
        [Parameter(Mandatory)][string]$Name
    )

    $presets = Read-IUKCustomPresets -StorePath $StorePath
    if (-not $presets.Contains($Name)) {
        return $false
    }

    $presets.Remove($Name)
    Write-IUKCustomPresets -StorePath $StorePath -Presets $presets
    return $true
}

function Export-IUKPreset {
    param(
        [string]$StorePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'presets.json'),
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$OutPath
    )

    $preset = Get-IUKPresetByName -StorePath $StorePath -Name $Name
    $json = ConvertTo-Json -InputObject $preset.Config -Depth 100 -WarningAction Stop -ErrorAction Stop
    Set-Content -LiteralPath $OutPath -Value $json -Encoding utf8 -ErrorAction Stop
}

function Import-IUKPreset {
    param(
        [string]$StorePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'presets.json'),
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$InPath,
        [string]$Description = ''
    )

    $config = Get-Content -LiteralPath $InPath -Raw -ErrorAction Stop |
        ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    if ($config -isnot [System.Collections.IDictionary]) {
        throw "Config file '$InPath' must contain a JSON object."
    }

    Save-IUKPreset -StorePath $StorePath -Name $Name -Config $config -Description $Description
}
