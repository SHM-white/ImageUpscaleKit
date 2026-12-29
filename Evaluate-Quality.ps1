#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ReferenceDir,
    [Parameter(Mandatory)][string]$UpscaledDir,
    [double]$MinPsnrY = 28.0,
    [double]$MinSsimY = 0.85,
    [string]$CsvOut,
    [string]$MdOut = '',
    [switch]$Json,
    [switch]$Strict
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src/QualityEvaluator.ps1')

$evaluation = Invoke-IUKQualityEvaluation -ReferenceDir $ReferenceDir -UpscaledDir $UpscaledDir -MinPsnrY $MinPsnrY -MinSsimY $MinSsimY
if ($CsvOut) {
    Export-IUKQualityCsv -Evaluation $evaluation -Path $CsvOut
}
if ($MdOut -or -not $Json) {
    $markdown = Format-IUKQualityMarkdown -Evaluation $evaluation
    if ($MdOut) {
        try {
            $markdownPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MdOut)
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($markdownPath))
            [System.IO.File]::WriteAllLines($markdownPath, [string[]]$markdown, [System.Text.UTF8Encoding]::new($false))
        } catch {
            Write-Error -ErrorRecord $_ -ErrorAction Continue
        }
    }
}
if ($Json) {
    $evaluation | ConvertTo-Json -Depth 5
} else {
    $markdown
}

if ($Strict -and ($evaluation.OutlierCount -gt 0 -or $evaluation.FailedCount -gt 0)) {
    exit 1
}
exit 0
