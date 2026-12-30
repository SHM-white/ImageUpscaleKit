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
    [switch]$Strict,
    [string]$JsonOut = ''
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
if ($Json -or $JsonOut) {
    $jsonText = $evaluation | ConvertTo-Json -Depth 5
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
if ($Json) {
    $jsonText
} else {
    $markdown
}

if ($Strict -and ($evaluation.OutlierCount -gt 0 -or $evaluation.FailedCount -gt 0)) {
    exit 1
}
exit 0
