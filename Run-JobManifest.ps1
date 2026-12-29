#Requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ManifestPath,
    [switch]$DryRun,
    [string]$WriteChecksumPath,
    [switch]$Json
)

. (Join-Path $PSScriptRoot 'src/JobManifest.ps1')

$planParameters = @{
    ManifestPath = $ManifestPath
    DryRun = $DryRun
}
if ($PSBoundParameters.ContainsKey('WriteChecksumPath')) {
    $planParameters.WriteChecksumPath = $WriteChecksumPath
}

$summary = Invoke-IUKJobManifestPlan @planParameters
if ($Json) {
    $summary | ConvertTo-Json -Depth 8
} else {
    $summary | Format-Table JobCount, PlannedCount, FailedCount, DryRun, Ok -AutoSize
    foreach ($message in $summary.Errors) {
        [Console]::Error.WriteLine($message)
    }
}

if ($summary.Ok) { exit 0 }
exit 1
