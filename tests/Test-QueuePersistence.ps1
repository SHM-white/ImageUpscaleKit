$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\BatchQueue.ps1')
Add-Type -AssemblyName System.Drawing

function Assert($Cond, [string]$Msg) {
    if (-not $Cond) { throw "Assertion failed: $Msg" }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("iuk-qpersist-" + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($tmp)
try {
    $in1 = Join-Path $tmp 'a.png'
    $in2 = Join-Path $tmp 'b.png'
    $missing = Join-Path $tmp 'gone.png'
    $out1 = Join-Path $tmp 'a_out.png'

    foreach ($spec in @(@{p=$in1; w=100; h=100}, @{p=$in2; w=200; h=100}, @{p=$out1; w=1000; h=500})) {
        $bmp = [System.Drawing.Bitmap]::new($spec.w, $spec.h)
        try { $bmp.Save($spec.p, [System.Drawing.Imaging.ImageFormat]::Png) }
        finally { $bmp.Dispose() }
    }

    $q = [System.Collections.Generic.List[object]]::new()
    $it1 = New-IUKQueueItem -InputPath $in1 -Engine 'comfyui'
    $it1.Status = '已完成'
    $it1.OutputPath = $out1
    $it1.ElapsedMs = 500.0
    [void]$it1.Results.Add([pscustomobject]@{
        Id = 'r1'; Label = 'comfyui (0.5s)'; Engine = 'comfyui'; Model = ''; FilePath = $out1; ElapsedMs = 500.0
    })
    [void]$it1.Results.Add([pscustomobject]@{
        Id = 'r-gone'; Label = 'stale'; Engine = 'comfyui'; Model = ''; FilePath = (Join-Path $tmp 'missing_out.png'); ElapsedMs = 100.0
    })
    [void]$q.Add($it1)

    $it2 = New-IUKQueueItem -InputPath $in2 -Engine 'ncnn'
    $it2.Status = '处理中'
    [void]$q.Add($it2)

    $it3 = New-IUKQueueItem -InputPath $missing -Engine 'anime4kcpp'
    $it3.Status = '待处理'
    [void]$q.Add($it3)

    $statePath = Join-Path $tmp 'queue-state.json'
    Save-IUKQueueState -Queue $q -StatePath $statePath
    Assert (Test-Path -LiteralPath $statePath -PathType Leaf) 'State file missing'

    $restored = Restore-IUKQueueState -StatePath $statePath
    Assert ($restored.Items.Count -eq 2) "Expected 2 restored items, got $($restored.Items.Count)"
    Assert ($restored.RecoveredCount -eq 1) "Expected 1 recovered item, got $($restored.RecoveredCount)"
    Assert ($restored.SkippedMissingCount -eq 1) "Expected 1 skipped missing item, got $($restored.SkippedMissingCount)"
    Assert ($restored.Items[0].Status -eq '已完成') 'Item 1 status mismatch'
    Assert ($restored.Items[0].Results.Count -eq 1) "Expected missing result filtered out, got $($restored.Items[0].Results.Count)"
    Assert ($restored.Items[1].Status -eq '待处理') 'In-progress item should reset to pending'

    $rows = @(Get-IUKQueueTelemetryRows -Queue $restored.Items)
    Assert ($rows.Count -eq 2) "Expected 2 telemetry rows, got $($rows.Count)"
    Assert ($rows[0].InputWidth -eq 100 -and $rows[0].OutputWidth -eq 1000 -and $rows[0].OutputHeight -eq 500) 'Dimension mismatch'
    # 0.5 MP / 0.5s = 1.0 MP/s
    Assert ([math]::Abs($rows[0].MegapixelsPerSec - 1.0) -lt 0.01) "Expected ~1.0 MP/s, got $($rows[0].MegapixelsPerSec)"

    $csvPath = Join-Path $tmp 'report.csv'
    $jsonPath = Join-Path $tmp 'report.json'
    $rCsv = Export-IUKQueueReport -Queue $restored.Items -OutputPath $csvPath
    $rJson = Export-IUKQueueReport -Queue $restored.Items -OutputPath $jsonPath
    Assert ($rCsv.RowCount -eq 2 -and (Test-Path -LiteralPath $csvPath)) 'CSV export failed'
    Assert ($rJson.RowCount -eq 2 -and (Test-Path -LiteralPath $jsonPath)) 'JSON export failed'
    $csvBytes = [IO.File]::ReadAllBytes($csvPath)
    Assert ($csvBytes.Length -ge 3 -and $csvBytes[0] -eq 0xEF -and $csvBytes[1] -eq 0xBB -and $csvBytes[2] -eq 0xBF) 'CSV missing UTF-8 BOM'
    $parsedJson = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert ($parsedJson.Count -eq 2) 'JSON row count mismatch'

    Write-Host 'PASS: Queue persistence, crash recovery, missing-file skip, telemetry MP/s, and CSV/JSON export.' -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
