#Requires -Version 7.0

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'src/PresetProfiles.ps1')

function Assert-True {
    param([bool]$Condition, [string]$Message)

    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Throws {
    param([scriptblock]$Operation, [string]$Message)

    try {
        $null = & $Operation
    } catch {
        return
    }

    throw $Message
}

$tempDir = Join-Path ([IO.Path]::GetTempPath()) "iuk-presets-$([guid]::NewGuid())"
$storePath = Join-Path $tempDir 'presets.json'
$exportPath = Join-Path $tempDir 'export.json'
$cliPath = Join-Path $repoRoot 'Manage-Presets.ps1'

try {
    $null = [IO.Directory]::CreateDirectory($tempDir)

    $builtIn = Get-IUKBuiltInPresets
    $expectedNames = @('anime-fast', 'anime-quality', 'photo-4x', 'comfyui-xpu')
    Assert-True ($builtIn.Count -eq $expectedNames.Count) 'Expected four built-in presets.'
    foreach ($name in $expectedNames) {
        Assert-True ($builtIn.Contains($name)) "Missing built-in preset '$name'."
        $validation = Test-IUKConfigObject -Config $builtIn[$name].Config
        Assert-True $validation.Ok "Built-in preset '$name' is invalid: $($validation.Errors -join ' ')"
    }

    $presets = Get-IUKPresetStore -StorePath $storePath
    Assert-True ($presets.Count -eq 4) 'A missing store should expose all built-ins.'
    Assert-True (-not (Remove-IUKPreset -StorePath $storePath -Name 'anime-fast')) 'A built-in should be protected.'

    $config = $builtIn['photo-4x'].Config
    $null = Save-IUKPreset -StorePath $storePath -Name 'my-photo' -Config $config -Description 'Custom photo preset'
    $presets = Get-IUKPresetStore -StorePath $storePath
    Assert-True ($presets.Count -eq 5) 'The custom preset should be merged with the built-ins.'
    Assert-True ($presets['my-photo'].Description -eq 'Custom photo preset') 'The description should persist.'
    Assert-True ($presets['my-photo'].Config.ncnn.scale -eq 4) 'The saved config should persist.'

    Export-IUKPreset -StorePath $storePath -Name 'my-photo' -OutPath $exportPath
    $exported = Get-Content -LiteralPath $exportPath -Raw | ConvertFrom-Json -NoEnumerate
    $validation = Test-IUKConfigObject -Config $exported
    Assert-True ($validation.Ok -and $exported.ncnn.tile -eq 512) 'The export should contain the config.'

    $null = Import-IUKPreset -StorePath $storePath -Name 'imported-photo' -InPath $exportPath -Description 'Imported preset'
    $presets = Get-IUKPresetStore -StorePath $storePath
    Assert-True ($presets['imported-photo'].Config.ncnn.scale -eq 4) 'The imported config should persist.'
    Assert-True ($presets['imported-photo'].Description -eq 'Imported preset') 'The import description should persist.'

    $null = Save-IUKPreset -StorePath $storePath -Name 'anime-fast' -Config $config
    $presets = Get-IUKPresetStore -StorePath $storePath
    Assert-True ($presets['anime-fast'].Config.engine -eq 'ncnn') 'A custom preset should override the built-in.'
    Assert-True (Remove-IUKPreset -StorePath $storePath -Name 'anime-fast') 'The custom override should be removable.'
    $presets = Get-IUKPresetStore -StorePath $storePath
    Assert-True ($presets['anime-fast'].Config.engine -eq 'anime4kcpp') 'Removing the override should restore the built-in.'

    Assert-True (Remove-IUKPreset -StorePath $storePath -Name 'my-photo') 'The saved preset should be removable.'
    Assert-True (Remove-IUKPreset -StorePath $storePath -Name 'imported-photo') 'The imported preset should be removable.'
    $presets = Get-IUKPresetStore -StorePath $storePath
    Assert-True ($presets.Count -eq 4) 'Removed presets should disappear from the merged store.'
    Assert-True (-not (Remove-IUKPreset -StorePath $storePath -Name 'my-photo')) 'Removing a missing name should return false.'

    Assert-Throws {
        Save-IUKPreset -StorePath $storePath -Name 'invalid name' -Config $config
    } 'An invalid preset name should be rejected.'
    Assert-Throws {
        Save-IUKPreset -StorePath $storePath -Name 'invalid-config' -Config @{ engine = 'invalid'; output_suffix = '_test' }
    } 'An invalid preset config should be rejected.'

    $listOutput = & pwsh -NoProfile -NonInteractive -File $cliPath -Action list -StorePath $storePath -Json
    Assert-True ($LASTEXITCODE -eq 0) 'The list CLI action should exit 0.'
    $listed = ($listOutput -join [Environment]::NewLine) | ConvertFrom-Json -NoEnumerate
    Assert-True ($listed.Count -eq 4 -and 'anime-fast' -in $listed.Name) 'The list CLI action should return the four built-ins.'

    $showOutput = & pwsh -NoProfile -NonInteractive -File $cliPath -Action show -Name 'anime-fast' -StorePath $storePath -Json
    Assert-True ($LASTEXITCODE -eq 0) 'The show CLI action should exit 0.'
    $shown = ($showOutput -join [Environment]::NewLine) | ConvertFrom-Json -NoEnumerate
    Assert-True ($shown.Name -eq 'anime-fast' -and $shown.Config.engine -eq 'anime4kcpp') 'The show CLI action should return anime-fast.'

    Write-Output 'PASS: PresetProfiles CRUD, validation, import/export, and CLI tests.'
} finally {
    if (Test-Path -LiteralPath $tempDir -PathType Container) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force
    }
}
