#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Path,
    [ValidateSet('ncnn', 'anime4kcpp', 'realcugan', 'comfyui')][string]$Engine = 'ncnn',
    [ValidateSet(2, 3, 4)][int]$Scale = 2,
    [double]$VramGb = 8,
    [ValidateSet('fp16', 'fp32')][string]$Precision = 'fp16',
    [switch]$Json,
    [string]$MdOut = '',
    [string]$CsvOut = '',
    [string]$JsonOut = ''
)

. (Join-Path $PSScriptRoot 'src/TilePlanner.ps1')

try {
    $summary = Get-IUKBatchUpscalePlan -Paths $Path -Engine $Engine -Scale $Scale -VramGb $VramGb -Precision $Precision
} catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}

if ($MdOut -or $CsvOut -or -not $Json) {
    $rows = foreach ($item in $summary.Items) {
        if ($item.Ok) {
            $plan = $item.Plan
            [pscustomobject]@{
                Path = $item.Path
                Input = '{0}x{1} {2}' -f $plan.Width, $plan.Height, $item.Dimensions.Format
                Output = '{0}x{1}' -f $plan.OutputWidth, $plan.OutputHeight
                Tile = $plan.RecommendedTile
                Batch = $plan.RecommendedBatchSize
                'Untiled MB' = [math]::Round($plan.EstimatedPeakMb)
                Note = $plan.Warning
            }
        } else {
            [pscustomobject]@{
                Path = $item.Path
                Input = $null
                Output = $null
                Tile = $null
                Batch = $null
                'Untiled MB' = $null
                Note = $item.Error
            }
        }
    }
    $planSummary = '{0} {1}x ({2}) | Worst-case tile {3} | Safe batch {4} | Failed {5}' -f
        $Engine, $Scale, $Precision, $summary.WorstCaseTile, $summary.SafeBatchSize, $summary.FailedCount
}

if ($Json -or $JsonOut) {
    $jsonText = $summary | ConvertTo-Json -Depth 6
}

if ($Json) {
    $jsonText
} else {
    $rows | Format-Table Path, Input, Output, Tile, Batch, 'Untiled MB', Note -AutoSize -Wrap | Out-String
    $planSummary
}

if ($MdOut) {
    $markdown = @(
        '# Upscale plan'
        ''
        $planSummary
        ''
        '| Path | Input | Output | Tile | Batch | Untiled MB | Note |'
        '| --- | --- | --- | --- | --- | --- | --- |'
        foreach ($row in $rows) {
            $cells = $row.Path, $row.Input, $row.Output, $row.Tile, $row.Batch, $row.'Untiled MB', $row.Note
            $escapedCells = foreach ($cell in $cells) {
                ([string]$cell) -replace '([\\`*_\[\]<>|])', '\$1' -replace '\r\n|\r|\n', ' '
            }
            '| {0} |' -f ($escapedCells -join ' | ')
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
        $rows | Export-Csv -LiteralPath $CsvOut -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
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

if ($summary.FailedCount -eq 0) { exit 0 }
exit 1
