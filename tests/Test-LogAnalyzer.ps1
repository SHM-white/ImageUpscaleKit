#Requires -Version 7.0

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'src/LogAnalyzer.ps1')

function Assert-Equal {
    param([string]$Label, [object]$Actual, [object]$Expected)

    if ($Actual -ne $Expected) {
        throw "$Label expected '$Expected', got '$Actual'."
    }
}

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "Test-LogAnalyzer-$([guid]::NewGuid().ToString('N'))"
$csvPath = Join-Path $tempDir 'run.csv'
$jsonPath = Join-Path $tempDir 'queue.json'
$markdownPath = Join-Path $tempDir 'summary.md'
[void][System.IO.Directory]::CreateDirectory($tempDir)

try {
    $csv = @'
Status,DurationMs,ElapsedMs,DurationSec,MegapixelsPerSec,Error
Succeeded,100,,,4,
Failed,,200,,,Request timed out
Skipped,,,0.3,,
Success,,,,8,
'@
    Set-Content -LiteralPath $csvPath -Value $csv
    $entries = @(Import-IUKRunLogEntries -Path $csvPath)
    Assert-Equal 'CSV entry count' $entries.Count 4

    $summary = Get-IUKRunLogSummary -Entries $entries
    Assert-Equal 'Total' $summary.Total 4
    Assert-Equal 'Succeeded' $summary.Succeeded 2
    Assert-Equal 'Failed' $summary.Failed 1
    Assert-Equal 'Skipped' $summary.Skipped 1
    Assert-Equal 'Success rate' $summary.SuccessRatePct 50
    Assert-Equal 'Failure rate' $summary.FailureRatePct 25
    Assert-Equal 'CSV P50 (ms)' $summary.P50DurationMs 200
    Assert-Equal 'CSV P95 (ms)' $summary.P95DurationMs 300
    Assert-Equal 'CSV maximum (ms)' $summary.MaxDurationMs 300
    Assert-Equal 'Average throughput' $summary.AvgMegapixelsPerSec 6
    Assert-Equal 'CSV timeout count' $summary.FailureTaxonomy['timeout'] 1

    $durations = foreach ($ms in 20..1) {
        [pscustomobject]@{ Status = 'Succeeded'; DurationMs = $ms }
    }
    $percentiles = Get-IUKRunLogSummary -Entries $durations
    Assert-Equal 'Nearest-rank P50 (ms)' $percentiles.P50DurationMs 10
    Assert-Equal 'Nearest-rank P95 (ms)' $percentiles.P95DurationMs 19
    Assert-Equal 'Maximum (ms)' $percentiles.MaxDurationMs 20

    $json = @'
[
    {"Status":"Failed","ErrorMessage":"Deadline exceeded"},
    {"Status":"failure","ErrorCode":"TIMEOUT"},
    {"Status":"Error","Error":"CUDA out of memory"},
    {"Status":"Failed","ErrorType":"MemoryError"},
    {"Status":"Failed","Error":"FileNotFoundException: input.png"},
    {"Status":"Failed","Error":"Node 'Upscaler' not found"},
    {"Status":"Failed","ErrorCode":"CUDA_ON_XPU"},
    {"Status":"Failed","Error":"I/O error writing image"},
    {"Status":"Failed"},
    {"Status":"Succeeded","Error":"Ignore this timeout on a successful run"}
]
'@
    Set-Content -LiteralPath $jsonPath -Value $json
    $entries = @(Import-IUKRunLogEntries -Path $jsonPath)
    Assert-Equal 'JSON array count' $entries.Count 10
    $taxonomy = (Get-IUKRunLogSummary -Entries $entries).FailureTaxonomy
    $expectedTaxonomy = @{ timeout = 2; oom = 2; missing_file = 1; missing_node = 1; cuda_on_xpu = 1; io = 1; other = 1 }
    Assert-Equal 'Taxonomy category count' $taxonomy.Count $expectedTaxonomy.Count
    foreach ($category in $expectedTaxonomy.Keys) {
        Assert-Equal "Taxonomy $category" $taxonomy[$category] $expectedTaxonomy[$category]
    }

    $singleEntry = '{"Status":"succeeded","DurationMs":12}'
    foreach ($json in @($singleEntry, "[$singleEntry]")) {
        Set-Content -LiteralPath $jsonPath -Value $json
        $entries = @(Import-IUKRunLogEntries -Path $jsonPath)
        Assert-Equal 'Single JSON entry count' $entries.Count 1
        Assert-Equal 'Single JSON entry duration' $entries[0].DurationMs 12
    }

    $markdown = Format-IUKRunLogMarkdown -Summary $summary
    Assert-Equal 'Markdown heading' ($markdown -match '(?m)^# Run Log Summary\r?$') $true
    Assert-Equal 'Markdown failure rate' ($markdown -match '\| Failure rate \| 25\.00% \|') $true
    Assert-Equal 'Markdown P95' ($markdown -match '\| P95 duration \(ms\) \| 300 \|') $true
    Assert-Equal 'Markdown taxonomy' ($markdown -match '\| timeout \| 1 \|') $true

    foreach ($json in @('[]', '')) {
        Set-Content -LiteralPath $jsonPath -Value $json
        $entries = @(Import-IUKRunLogEntries -Path $jsonPath)
        Assert-Equal 'Empty import count' $entries.Count 0
        $empty = Get-IUKRunLogSummary -Entries $entries
        Assert-Equal 'Empty total' $empty.Total 0
        Assert-Equal 'Empty success rate' $empty.SuccessRatePct 0
        Assert-Equal 'Empty failure rate' $empty.FailureRatePct 0
        Assert-Equal 'Empty P50' $empty.P50DurationMs 0
        Assert-Equal 'Empty P95' $empty.P95DurationMs 0
        Assert-Equal 'Empty maximum' $empty.MaxDurationMs 0
        Assert-Equal 'Empty throughput' $empty.AvgMegapixelsPerSec $null
        Assert-Equal 'Empty taxonomy' $empty.FailureTaxonomy.Count 0
    }

    $cliPath = Join-Path $repoRoot 'Analyze-RunLogs.ps1'
    $pwshName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    $pwshPath = Join-Path $PSHOME $pwshName
    $output = & $pwshPath -NoProfile -NonInteractive -File $cliPath -Path $csvPath -MdOut $markdownPath -Json -MaxFailureRatePct 25
    Assert-Equal 'CLI exit at threshold' $LASTEXITCODE 0
    $cliSummary = ConvertFrom-Json -InputObject ($output -join "`n")
    Assert-Equal 'CLI JSON failure rate' $cliSummary.FailureRatePct 25
    Assert-Equal 'CLI JSON taxonomy' $cliSummary.FailureTaxonomy.timeout 1
    Assert-Equal 'CLI Markdown file' ((Get-Content -LiteralPath $markdownPath -Raw).TrimEnd()) $markdown

    $output = & $pwshPath -NoProfile -NonInteractive -File $cliPath -Path $csvPath -Json -MaxFailureRatePct 24
    Assert-Equal 'CLI exit above threshold' $LASTEXITCODE 1
    $cliSummary = ConvertFrom-Json -InputObject ($output -join "`n")
    Assert-Equal 'CLI JSON after threshold failure' $cliSummary.Total 4
} finally {
    foreach ($file in @($csvPath, $jsonPath, $markdownPath)) {
        [System.IO.File]::Delete($file)
    }
    [System.IO.Directory]::Delete($tempDir)
}

'PASS: LogAnalyzer import, percentiles, taxonomy, and CLI tests.'
