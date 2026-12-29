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
    [string]$Preset = '',
    [string]$MdOut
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
$reportPath = $null
if (-not [string]::IsNullOrWhiteSpace($MdOut)) {
    try {
        $provider = $drive = $null
        $reportPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MdOut, [ref]$provider, [ref]$drive)
        if ($provider.Name -ne 'FileSystem') { throw 'The report path must be on the file system.' }
        $stateFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StatePath)
        if ($reportPath -eq $stateFile) { throw 'The report path must differ from the watch state path.' }
    } catch {
        Write-Warning "Could not use Markdown report path '$MdOut': $($_.Exception.Message)"
        $reportPath = $null
    }
}

if ($reportPath) {
    $reportDirectory = [System.IO.Path]::GetDirectoryName($reportPath)
    $reportEncoding = [System.Text.UTF8Encoding]::new($false)
    $mode = if ($DryRun) { 'Dry run' } else { 'Watch' }
    $processedLabel = if ($DryRun) { 'Ready to process' } else { 'Processed' }
    $processedCount = $skippedCount = 0
    $reportWriteFailed = $false
}

do {
    $pass = Invoke-IUKWatchPass @passParams -Recurse:$Recurse -DryRun:$DryRun
    $passes.Add($pass)
    $failedCount += $pass.Failed.Count

    if ($reportPath) {
        $processedCount += $pass.Processed.Count
        $skippedCount += $pass.Skipped.Count
        $report = @(
            '# Watch folder summary'
            ''
            ('- Watch folder: `{0}`' -f $WatchDir)
            ('- Output folder: `{0}`' -f $OutputDir)
            "- Mode: $mode"
            "- Completed passes: $($passes.Count)"
            "- ${processedLabel}: $processedCount"
            "- Skipped: $skippedCount"
            "- Failed: $failedCount"
            ''
        ) -join [Environment]::NewLine
        try {
            [void][System.IO.Directory]::CreateDirectory($reportDirectory)
            [System.IO.File]::WriteAllText($reportPath, $report, $reportEncoding)
            $reportWriteFailed = $false
        } catch {
            if (-not $reportWriteFailed) {
                Write-Warning "Could not write Markdown report '$reportPath': $($_.Exception.Message)"
            }
            $reportWriteFailed = $true
        }
    }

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
