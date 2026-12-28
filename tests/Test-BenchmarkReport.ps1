$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\BenchmarkReport.ps1')

$testDir = Join-Path $root ('temp/bench-report-test-' + [guid]::NewGuid().ToString('N'))
try {
    $backends = @(
        [pscustomobject]@{ Backend = 'Fast-LowQ'; Model = 'Fast'; Status = 'Success (1/1)'; Device = 'Test GPU'; ColdStartMs = 75; WarmAvgMs = 50; AvgPsnrY = 30.0; AvgPsnrRgb = 29.0; AvgSsimY = 0.9 }
        [pscustomobject]@{ Backend = 'Balanced'; Model = 'Balanced <model>'; Status = 'Success (1/1)'; Device = 'Test GPU'; ColdStartMs = 140; WarmAvgMs = 120; AvgPsnrY = 33.5; AvgPsnrRgb = 32.5; AvgSsimY = 0.95 }
        [pscustomobject]@{ Backend = 'Dominated'; Model = 'Slow'; Status = 'Success (1/1)'; Device = 'Test GPU'; ColdStartMs = 230; WarmAvgMs = 200; AvgPsnrY = 32.0; AvgPsnrRgb = 31.0; AvgSsimY = 0.92 }
        [pscustomobject]@{ Backend = 'Broken'; Model = 'Broken'; Status = 'Failed'; ColdStartMs = ''; WarmAvgMs = 'N/A'; AvgPsnrY = 'NaN'; AvgPsnrRgb = 'N/A'; AvgSsimY = 'N/A'; ColdStartError = 'Test startup failure'; ColdStartLog = 'test-startup.log' }
        [pscustomobject]@{ Backend = 'Unavailable'; Model = 'Optional'; Status = 'Skipped'; ColdStartMs = 'N/A'; WarmAvgMs = 'N/A'; AvgPsnrY = 'N/A'; AvgPsnrRgb = 'N/A'; AvgSsimY = 'N/A'; SkipReason = 'Test backend unavailable' }
    )

    $front = @(Get-IUKParetoFrontPoints @($backends[2], $backends[1], $backends[0]))
    if ($front.Count -ne 2 -or $front[0].Backend -cne 'Fast-LowQ' -or $front[1].Backend -cne 'Balanced') {
        throw 'Expected only Fast-LowQ and Balanced on the Pareto frontier, in that order.'
    }

    $adversarialName = '测试 <img src=x onerror=alert(1)> & "quote".png'
    $records = foreach ($backend in $backends) {
        $status = if ($backend.Status -like 'Success*') { 'Success' } else { $backend.Status }
        $recordError = switch ($status) {
            'Failed' { 'Test failure <broken> & "quoted"' }
            'Skipped' { $backend.SkipReason }
            default { '' }
        }
        [pscustomobject]@{
            Backend = $backend.Backend
            Model = $backend.Model
            Device = $backend.Device
            Category = 'Anime & line art'
            ImageFile = $adversarialName
            InputResolution = '100x100'
            OutputResolution = if ($status -eq 'Success') { '200x200' } else { '' }
            ColdStartMs = $backend.ColdStartMs
            ColdStartError = $backend.ColdStartError
            ColdStartLog = $backend.ColdStartLog
            ElapsedMs = $backend.WarmAvgMs
            PsnrY = $backend.AvgPsnrY
            PsnrRgb = $backend.AvgPsnrRgb
            SsimY = $backend.AvgSsimY
            Status = $status
            Error = $recordError
        }
    }

    $htmlPath = Join-Path $testDir 'benchmark_report.html'
    $result = Export-IUKBenchmarkHtmlReport -BackendSummaries $backends -Records $records -OutputPath $htmlPath `
        -Scale 2 -GpuSummary 'Test GPU <device>' -ComparisonManifestPath 'comparison & results.json'
    if ($result -cne $htmlPath -or -not (Test-Path -LiteralPath $htmlPath -PathType Leaf) -or
        (Get-Item -LiteralPath $htmlPath).Length -eq 0) {
        throw 'Expected a non-empty HTML report at the returned output path.'
    }
    $html = Get-Content -LiteralPath $htmlPath -Raw -Encoding utf8NoBOM
    if ($html -cnotmatch '<!DOCTYPE html>' -or $html -cnotmatch '<svg\b' -or $html -cnotmatch '<polyline\b') {
        throw 'Expected an HTML5 document with an inline SVG Pareto plot.'
    }
    if ($html -match '(?i)<(script|link|img)[^>]+https?://' -or $html -match '<script\b[^>]*\bsrc\s*=') {
        throw 'Expected a self-contained report with no external assets.'
    }
    if ($html.Contains('<img src=x') -or -not $html.Contains('&lt;img src=x') -or
        -not $html.Contains('Balanced &lt;model&gt;') -or -not $html.Contains('comparison &amp; results.json')) {
        throw 'Expected benchmark values to be escaped as HTML text and attributes.'
    }
    if (-not $html.Contains('<details><summary>错误详情</summary><pre>Test failure &lt;broken&gt; &amp; &quot;quoted&quot;')) {
        throw 'Expected an expandable error block with escaped content for the failed row.'
    }
    if ($html -cnotmatch 'data-sort-type="num"' -or $html -cnotmatch 'data-sort-val="120"' -or
        $html -cnotmatch 'data-filter="backend"' -or $html -cnotmatch 'data-filter="category"' -or $html -cnotmatch 'data-filter="status"') {
        throw 'Expected sortable overview cells and all three record filters.'
    }

    $emptyPath = Join-Path $testDir 'empty.html'
    $failedPath = Join-Path $testDir 'all-failed.html'
    $null = Export-IUKBenchmarkHtmlReport -OutputPath $emptyPath
    $null = Export-IUKBenchmarkHtmlReport -BackendSummaries @($backends[3]) -Records @($records[3]) -OutputPath $failedPath
    foreach ($path in $emptyPath, $failedPath) {
        $emptyHtml = Get-Content -LiteralPath $path -Raw -Encoding utf8NoBOM
        if ($emptyHtml -cnotmatch '<!DOCTYPE html>' -or $emptyHtml -cnotmatch '<svg\b' -or
            -not $emptyHtml.Contains('暂无可绘制的数值评测点') -or $emptyHtml -match '<circle\b') {
            throw "Expected an empty-state SVG in $path."
        }
    }

    $csvPath = Join-Path $testDir 'benchmark_results.csv'
    $csvRecords = $records + @(
        [pscustomobject]@{ Backend = 'Balanced'; Status = 'Success'; ElapsedMs = '180'; PsnrY = 'Infinity'; PsnrRgb = ''; SsimY = 'N/A' }
        [pscustomobject]@{ Backend = 'Balanced'; Status = 'Failed'; ElapsedMs = '9999'; Error = 'Test image failure' }
    )
    $csvRecords | Export-Csv -LiteralPath $csvPath -Encoding utf8NoBOM -NoTypeInformation
    $csvHtmlPath = Join-Path $testDir 'from-csv.html'
    $csvResult = Export-IUKBenchmarkHtmlFromCsv -CsvPath $csvPath -OutputPath $csvHtmlPath
    if ($csvResult -cne $csvHtmlPath -or -not (Test-Path -LiteralPath $csvHtmlPath -PathType Leaf)) {
        throw 'Expected the CSV report at the returned output path.'
    }
    $csvHtml = Get-Content -LiteralPath $csvHtmlPath -Raw -Encoding utf8NoBOM
    if ($csvHtml -cnotmatch '<svg\b' -or $csvHtml -cnotmatch '<circle\b' -or
        -not $csvHtml.Contains('Success (2/3)') -or -not $csvHtml.Contains('test-startup.log') -or
        -not $csvHtml.Contains('Balanced (Balanced &lt;model&gt;): 150 ms, 33.5 dB, SSIM 0.95')) {
        throw 'Expected the CSV report to retain diagnostics and aggregate finite metrics from successful rows.'
    }
} finally {
    if (Test-Path -LiteralPath $testDir -PathType Container) {
        $resolvedTestDir = (Resolve-Path -LiteralPath $testDir).ProviderPath
        $tempRoot = [System.IO.Path]::GetFullPath((Join-Path $root 'temp')) + [System.IO.Path]::DirectorySeparatorChar
        if (-not $resolvedTestDir.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Test directory is outside the expected temporary parent directory ($resolvedTestDir)."
        }
        Remove-Item -LiteralPath $resolvedTestDir -Recurse -Force
    }
}

Write-Host 'PASS: BenchmarkReport Pareto, XSS escaping, empty-state, and CSV round-trip tests.'
