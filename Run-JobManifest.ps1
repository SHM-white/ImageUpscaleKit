#Requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ManifestPath,
    [switch]$DryRun,
    [string]$WriteChecksumPath,
    [switch]$Json,
    [string]$MdOut = ''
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

if ($MdOut) {
    $markdown = @(
        '# Job manifest summary'
        ''
        '| Jobs | Planned | Failed | Dry run | OK |'
        '| --- | --- | --- | --- | --- |'
        '| {0} | {1} | {2} | {3} | {4} |' -f
            $summary.JobCount, $summary.PlannedCount, $summary.FailedCount, $summary.DryRun, $summary.Ok
        if ($summary.Errors) {
            ''
            '## Errors'
            ''
            foreach ($message in $summary.Errors) {
                $errorLine = ([string]$message) -replace '([\\`*_\[\]<>])', '\$1' -replace '\r\n|\r|\n', ' '
                '- {0}' -f $errorLine
            }
        }
    )
    try {
        $markdownPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MdOut)
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($markdownPath))
        [System.IO.File]::WriteAllLines($markdownPath, [string[]]$markdown, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

if ($summary.Ok) { exit 0 }
exit 1
