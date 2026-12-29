#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WatchDir,
    [Parameter(Mandatory)][string]$OutputDir,
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json'),
    [ValidateSet(2, 4)][int]$Scale = 2,
    [int]$IntervalSeconds = 3,
    [int]$StabilityWaitMs = 250,
    [string]$StatePath = '',
    [switch]$Recurse,
    [switch]$DryRun,
    [switch]$Once,
    [int]$MaxPasses = 0,
    [string]$Preset = ''
)

if ($Preset -ne '') {
    . (Join-Path $PSScriptRoot 'src\PresetProfiles.ps1')
    $null = Get-IUKPresetByName -StorePath (Join-Path $PSScriptRoot 'presets.json') -Name $Preset
}

. (Join-Path $PSScriptRoot 'src\WatchFolder.ps1')

if ($PSBoundParameters.ContainsKey('ConfigPath') -and -not [string]::IsNullOrWhiteSpace($ConfigPath)) {
    . (Join-Path $PSScriptRoot 'src\ConfigValidator.ps1')
    $result = Test-IUKConfigFile -Path $ConfigPath
    if (-not $result.Ok) {
        throw "Config validation failed for '$ConfigPath'. $($result.Errors -join ' ')"
    }
}

if ([string]::IsNullOrWhiteSpace($StatePath)) {
    $StatePath = Join-Path $WatchDir '.watch-state.json'
}

$passParams = @{
    WatchDir = $WatchDir
    OutputDir = $OutputDir
    StatePath = $StatePath
    Scale = $Scale
    StabilityWaitMs = $StabilityWaitMs
}
if ($Preset -ne '') {
    if (-not (Get-Command Invoke-IUKWatchPass).Parameters.ContainsKey('Preset')) {
        throw "The watch pass cannot forward preset '$Preset' to Upscale.ps1."
    }
    $passParams.Preset = $Preset
}
$passes = [System.Collections.Generic.List[object]]::new()
$failedCount = 0
do {
    $pass = Invoke-IUKWatchPass @passParams -Recurse:$Recurse -DryRun:$DryRun
    $passes.Add($pass)
    $failedCount += $pass.Failed.Count

    if ($Once -or ($MaxPasses -gt 0 -and $passes.Count -ge $MaxPasses)) {
        break
    }
    Start-Sleep -Seconds $IntervalSeconds
} while ($true)

if ($failedCount -gt 0) {
    Write-Warning "Watch folder reported $failedCount file failure(s) across $($passes.Count) pass(es)."
    $global:LASTEXITCODE = 1
}

return $passes.ToArray()
