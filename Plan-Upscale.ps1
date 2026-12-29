#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Path,
    [ValidateSet('ncnn', 'anime4kcpp', 'realcugan', 'comfyui')][string]$Engine = 'ncnn',
    [ValidateSet(2, 3, 4)][int]$Scale = 2,
    [double]$VramGb = 8,
    [ValidateSet('fp16', 'fp32')][string]$Precision = 'fp16',
    [switch]$Json
)

. (Join-Path $PSScriptRoot 'src/TilePlanner.ps1')

try {
    $summary = Get-IUKBatchUpscalePlan -Paths $Path -Engine $Engine -Scale $Scale -VramGb $VramGb -Precision $Precision
} catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}

if ($Json) {
    $summary | ConvertTo-Json -Depth 6
} else {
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
            [pscustomobject]@{ Path = $item.Path; Note = $item.Error }
        }
    }
    $rows | Format-Table Path, Input, Output, Tile, Batch, 'Untiled MB', Note -AutoSize -Wrap | Out-String
    '{0} {1}x ({2}) | Worst-case tile {3} | Safe batch {4} | Failed {5}' -f
        $Engine, $Scale, $Precision, $summary.WorstCaseTile, $summary.SafeBatchSize, $summary.FailedCount
}

if ($summary.FailedCount -eq 0) { exit 0 }
exit 1
