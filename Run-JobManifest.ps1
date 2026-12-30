#Requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ManifestPath,
    [switch]$DryRun,
    [string]$WriteChecksumPath,
    [switch]$Json,
    [string]$MdOut = '',
    [string]$CsvOut = '',
    [string]$JsonOut = ''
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
if ($Json -or $JsonOut) {
    $jsonParameters = @{ Depth = 8 }
    if (-not $Json) {
        $jsonParameters.WarningAction = 'Ignore'
    }
    $jsonText = $summary | ConvertTo-Json @jsonParameters
}
if ($Json) {
    $jsonText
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

if ($CsvOut) {
    try {
        $csvPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsvOut)
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($csvPath))
        $summary.Results |
            Select-Object Id, InputPath, OutputDir, Ok, @{
                Name = 'Dimensions'
                Expression = { if ($null -ne $_.Dimensions) { $_.Dimensions | ConvertTo-Json -Depth 8 -Compress } }
            }, @{
                Name = 'Plan'
                Expression = { if ($null -ne $_.Plan) { $_.Plan | ConvertTo-Json -Depth 8 -Compress } }
            }, Sha256, Error |
            Export-Csv -LiteralPath $CsvOut -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

if ($JsonOut) {
    try {
        $jsonPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
        $jsonDirectory = [System.IO.Path]::GetDirectoryName($jsonPath)
        if ($jsonDirectory) {
            [void][System.IO.Directory]::CreateDirectory($jsonDirectory)
        }
        [System.IO.File]::WriteAllText($jsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

if ($summary.Ok) { exit 0 }
exit 1
