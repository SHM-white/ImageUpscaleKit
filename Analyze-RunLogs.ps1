#Requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Path,

    [string]$MdOut = '',
    [switch]$Json,
    [double]$MaxFailureRatePct = 100.0
)

. (Join-Path $PSScriptRoot 'src/LogAnalyzer.ps1')

$entries = @(Import-IUKRunLogEntries -Path $Path)
$summary = Get-IUKRunLogSummary -Entries $entries

if (-not $Json -or $MdOut) {
    $markdown = Format-IUKRunLogMarkdown -Summary $summary
    if ($MdOut) {
        Set-Content -LiteralPath $MdOut -Value $markdown -Encoding utf8NoBOM -ErrorAction Stop
    }
}

if ($Json) {
    $summary | ConvertTo-Json -Depth 4
} else {
    $markdown
}

if ($summary.FailureRatePct -gt $MaxFailureRatePct) { exit 1 }
exit 0
