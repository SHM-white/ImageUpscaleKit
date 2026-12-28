function ConvertTo-IUKHtmlEncoded([object]$Value) {
    if ($null -eq $Value) { return '' }
    return [System.Net.WebUtility]::HtmlEncode([string]$Value)
}

function ConvertTo-IUKNullableDouble([object]$Value) {
    if ($null -eq $Value) { return $null }

    $number = 0.0
    $parsed = [double]::TryParse(
        [string]$Value,
        [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture,
        [ref]$number
    )
    if ($parsed -and [double]::IsFinite($number)) { return $number }
    return $null
}

function Get-IUKBenchmarkValue([object]$Row, [string]$Field) {
    if ($Row -is [System.Collections.IDictionary]) { return $Row[$Field] }
    if ($null -ne $Row) {
        $property = $Row.PSObject.Properties[$Field]
        if ($null -ne $property) { return $property.Value }
    }
}

function Get-IUKBenchmarkMetricValues([object[]]$Rows, [string]$Field) {
    foreach ($row in $Rows) {
        $number = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $row $Field)
        if ($null -ne $number) { $number }
    }
}

function Format-IUKBenchmarkNumber([object]$Value) {
    $number = ConvertTo-IUKNullableDouble $Value
    if ($null -eq $number) { return 'N/A' }
    return $number.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-IUKNumericParetoPoints([object[]]$Points) {
    if ($null -eq $Points) { return }
    for ($index = 0; $index -lt $Points.Count; $index++) {
        $point = $Points[$index]
        $latency = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $point 'WarmAvgMs')
        $psnr = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $point 'AvgPsnrY')
        if ($null -ne $latency -and $null -ne $psnr) {
            [pscustomobject]@{ Index = $index; WarmAvgMs = $latency; AvgPsnrY = $psnr; Point = $point }
        }
    }
}

function Get-IUKParetoFrontPoints([object[]]$Points) {
    $ordered = Get-IUKNumericParetoPoints $Points |
        Sort-Object -Stable -Property 'WarmAvgMs', @{ Expression = 'AvgPsnrY'; Descending = $true }
    $bestPsnrSoFar = [double]::NegativeInfinity
    foreach ($entry in $ordered) {
        if ($entry.AvgPsnrY -gt $bestPsnrSoFar) {
            $bestPsnrSoFar = $entry.AvgPsnrY
            $entry.Point
        }
    }
}

function New-IUKParetoAxis([object[]]$Points, [string]$Field) {
    $range = $Points | Measure-Object -Property $Field -Minimum -Maximum
    # Scale before subtracting so even widely separated finite values fit in a double.
    $unit = [math]::Max(1.0, [math]::Max([math]::Abs([double]$range.Minimum), [math]::Abs([double]$range.Maximum)))
    $min = $range.Minimum / $unit
    $max = $range.Maximum / $unit
    $padding = if ($min -eq $max) { 0.1 } else { ($max - $min) * 0.08 }
    $limit = [double]::MaxValue / $unit
    $min = [math]::Max(-$limit, $min - $padding)
    $max = [math]::Min($limit, $max + $padding)
    return [pscustomobject]@{ Min = $min; Span = $max - $min; Unit = $unit }
}

function Build-IUKParetoSvg([object[]]$BackendSummaries) {
    $points = @(Get-IUKNumericParetoPoints $BackendSummaries)
    if ($points.Count -eq 0) {
        return @'
<svg viewBox="0 0 780 340" role="img" aria-label="暂无可绘制的数值评测点" xmlns="http://www.w3.org/2000/svg">
  <rect width="780" height="340" rx="12" fill="#111b2a"/>
  <text x="390" y="170" fill="#b7c5d8" font-family="system-ui, sans-serif" font-size="18" text-anchor="middle" dominant-baseline="middle">暂无可绘制的数值评测点</text>
</svg>
'@
    }

    $front = @(Get-IUKParetoFrontPoints $points)
    $frontIndices = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($point in $front) { [void]$frontIndices.Add($point.Index) }

    $culture = [Globalization.CultureInfo]::InvariantCulture
    $xAxis = New-IUKParetoAxis $points 'WarmAvgMs'
    $yAxis = New-IUKParetoAxis $points 'AvgPsnrY'
    $left = 82
    $right = 750
    $top = 26
    $bottom = 278
    $width = $right - $left
    $height = $bottom - $top
    $grid = foreach ($tick in 0..5) {
        $fraction = $tick / 5.0
        $x = ConvertTo-IUKHtmlEncoded (($left + $width * $fraction).ToString('0.##', $culture))
        $y = ConvertTo-IUKHtmlEncoded (($bottom - $height * $fraction).ToString('0.##', $culture))
        $xValue = [math]::Clamp(($xAxis.Min + $xAxis.Span * $fraction) * $xAxis.Unit, -[double]::MaxValue, [double]::MaxValue)
        $yValue = [math]::Clamp(($yAxis.Min + $yAxis.Span * $fraction) * $yAxis.Unit, -[double]::MaxValue, [double]::MaxValue)
        $xText = ConvertTo-IUKHtmlEncoded ($xValue.ToString('G6', $culture))
        $yText = ConvertTo-IUKHtmlEncoded ($yValue.ToString('G6', $culture))
        @"
    <line x1="$x" y1="26" x2="$x" y2="278" stroke="#2b3b50"/>
    <line x1="82" y1="$y" x2="750" y2="$y" stroke="#2b3b50"/>
    <text x="$x" y="299" text-anchor="middle">$xText</text>
    <text x="73" y="$y" text-anchor="end" dominant-baseline="middle">$yText</text>
"@
    }

    $positions = @{}
    foreach ($point in $points) {
        $xFraction = ($point.WarmAvgMs / $xAxis.Unit - $xAxis.Min) / $xAxis.Span
        $yFraction = ($point.AvgPsnrY / $yAxis.Unit - $yAxis.Min) / $yAxis.Span
        $positions[$point.Index] = [pscustomobject]@{
            X = $left + $width * $xFraction
            Y = $bottom - $height * $yFraction
        }
    }
    $frontCoordinates = foreach ($point in $front) {
        $position = $positions[$point.Index]
        '{0},{1}' -f $position.X.ToString('0.##', $culture), $position.Y.ToString('0.##', $culture)
    }
    $frontLine = if ($front.Count -gt 0) {
        '<polyline points="{0}" fill="none" stroke="#55e3ba" stroke-width="2" stroke-dasharray="6 5"/>' -f
            (ConvertTo-IUKHtmlEncoded ($frontCoordinates -join ' '))
    }

    # Draw frontier points last so coincident dominated points cannot cover them.
    $dots = foreach ($point in ($points | Sort-Object -Stable -Property { $frontIndices.Contains($_.Index) })) {
        $position = $positions[$point.Index]
        $x = ConvertTo-IUKHtmlEncoded ($position.X.ToString('0.##', $culture))
        $y = ConvertTo-IUKHtmlEncoded ($position.Y.ToString('0.##', $culture))
        $offset = if ($position.X -gt ($left + $right) / 2) { -9 } else { 9 }
        $anchor = if ($offset -lt 0) { 'end' } else { 'start' }
        $labelX = ConvertTo-IUKHtmlEncoded (($position.X + $offset).ToString('0.##', $culture))
        $labelY = ConvertTo-IUKHtmlEncoded (($position.Y - 8).ToString('0.##', $culture))
        $color = if ($frontIndices.Contains($point.Index)) { '#55e3ba' } else { '#839bb9' }
        $backend = Get-IUKBenchmarkValue $point.Point 'Backend'
        $model = Get-IUKBenchmarkValue $point.Point 'Model'
        $latency = Format-IUKBenchmarkNumber $point.WarmAvgMs
        $psnr = Format-IUKBenchmarkNumber $point.AvgPsnrY
        $ssim = Format-IUKBenchmarkNumber (Get-IUKBenchmarkValue $point.Point 'AvgSsimY')
        $tooltip = ConvertTo-IUKHtmlEncoded "$backend ($model): $latency ms, $psnr dB, SSIM $ssim"
        $label = ConvertTo-IUKHtmlEncoded $backend
        @"
    <circle cx="$x" cy="$y" r="5.5" fill="$color" stroke="#111b2a" stroke-width="1.5"><title>$tooltip</title></circle>
    <text x="$labelX" y="$labelY" text-anchor="$anchor" fill="$color" paint-order="stroke" stroke="#111b2a" stroke-width="3" pointer-events="none">$label</text>
"@
    }

    return @"
<svg viewBox="0 0 780 340" role="img" aria-label="连续推理耗时与平均 PSNR_Y 的 Pareto 散点图" xmlns="http://www.w3.org/2000/svg">
  <rect width="780" height="340" rx="12" fill="#111b2a"/>
  <g font-family="system-ui, sans-serif" font-size="11" fill="#b7c5d8">
$($grid -join "`n")
    <path d="M82 26V278H750" fill="none" stroke="#617693"/>
    <text x="416" y="325" font-size="13" text-anchor="middle">连续推理均值 (ms)</text>
    <text transform="translate(20 152) rotate(-90)" font-size="13" text-anchor="middle">平均 PSNR_Y (dB)</text>
    $frontLine
$($dots -join "`n")
  </g>
</svg>
"@
}

function Get-IUKBenchmarkStatusClass([object]$Status) {
    switch -Regex ([string]$Status) {
        '^Success(?:\s+\(\d+/\d+\))?$' { 'success'; break }
        '^Failed$' { 'failed'; break }
        '^Skipped$' { 'skipped'; break }
        default { 'unknown' }
    }
}

function Format-IUKBenchmarkStatus([object]$Status) {
    $statusClass = Get-IUKBenchmarkStatusClass $Status
    $label = if ([string]::IsNullOrWhiteSpace([string]$Status)) { 'N/A' } else { ConvertTo-IUKHtmlEncoded $Status }
    return '<span class="status status-{0}">{1}</span>' -f $statusClass, $label
}

function Export-IUKBenchmarkHtmlReport {
    param(
        [object[]]$BackendSummaries = @(),
        [object[]]$Records = @(),
        [Parameter(Mandatory)][string]$OutputPath,
        [int]$Scale = 2,
        [string]$GpuSummary = 'Unknown GPU',
        [string]$GeneratedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),
        [string]$ComparisonManifestPath = ''
    )

    $BackendSummaries = @($BackendSummaries | Where-Object { $null -ne $_ })
    $Records = @($Records | Where-Object { $null -ne $_ })
    $successCount = @($BackendSummaries | Where-Object {
        (Get-IUKBenchmarkStatusClass (Get-IUKBenchmarkValue $_ 'Status')) -eq 'success'
    }).Count
    $fastest = (Get-IUKBenchmarkMetricValues $BackendSummaries 'WarmAvgMs' | Measure-Object -Minimum).Minimum
    $bestPsnr = (Get-IUKBenchmarkMetricValues $BackendSummaries 'AvgPsnrY' | Measure-Object -Maximum).Maximum
    $bestSsim = (Get-IUKBenchmarkMetricValues $BackendSummaries 'AvgSsimY' | Measure-Object -Maximum).Maximum
    $backendCountText = ConvertTo-IUKHtmlEncoded "$($BackendSummaries.Count) / $successCount"
    $fastestText = ConvertTo-IUKHtmlEncoded (Format-IUKBenchmarkNumber $fastest)
    $bestPsnrText = ConvertTo-IUKHtmlEncoded (Format-IUKBenchmarkNumber $bestPsnr)
    $bestSsimText = ConvertTo-IUKHtmlEncoded (Format-IUKBenchmarkNumber $bestSsim)
    $scaleText = ConvertTo-IUKHtmlEncoded $Scale
    $gpuText = ConvertTo-IUKHtmlEncoded $GpuSummary
    $generatedText = ConvertTo-IUKHtmlEncoded $GeneratedAt
    $manifestHint = if (-not [string]::IsNullOrWhiteSpace($ComparisonManifestPath)) {
        '<p>图像对比清单 <code>{0}</code></p>' -f (ConvertTo-IUKHtmlEncoded $ComparisonManifestPath)
    }
    $svg = Build-IUKParetoSvg $BackendSummaries

    $columns = @(
        @{ Field = 'Backend'; Label = '后端'; Type = 'str' }
        @{ Field = 'Model'; Label = '模型 / 预设'; Type = 'str' }
        @{ Field = 'Status'; Label = '状态'; Type = 'str' }
        @{ Field = 'ColdStartMs'; Label = '冷启动 (ms)'; Type = 'num' }
        @{ Field = 'WarmAvgMs'; Label = '连续均值 (ms)'; Type = 'num' }
        @{ Field = 'AvgPsnrY'; Label = '平均 PSNR_Y (dB)'; Type = 'num' }
        @{ Field = 'AvgPsnrRgb'; Label = '平均 PSNR_RGB (dB)'; Type = 'num' }
        @{ Field = 'AvgSsimY'; Label = '平均 SSIM_Y'; Type = 'num' }
        @{ Field = 'Device'; Label = '设备'; Type = 'str' }
        @{ Field = 'Notes'; Label = '说明'; Type = 'str' }
    )
    $overviewHeaders = foreach ($column in $columns) {
        '<th scope="col" data-sort-type="{0}"><button type="button">{1}</button></th>' -f
            $column.Type, (ConvertTo-IUKHtmlEncoded $column.Label)
    }
    $overviewRows = foreach ($summary in $BackendSummaries) {
        $cells = foreach ($column in $columns) {
            $value = switch ($column.Field) {
                'Notes' {
                    $notes = foreach ($field in 'SkipReason', 'ColdStartError', 'ColdStartLog') {
                        $note = Get-IUKBenchmarkValue $summary $field
                        if (-not [string]::IsNullOrWhiteSpace([string]$note) -and $note -ne 'N/A') { $note }
                    }
                    $notes -join "`n"
                }
                default { Get-IUKBenchmarkValue $summary $column.Field }
            }
            if ($column.Type -eq 'num') { $value = Format-IUKBenchmarkNumber $value }
            $sortValue = ConvertTo-IUKHtmlEncoded $value
            $content = if ($column.Field -eq 'Status') { Format-IUKBenchmarkStatus $value } else { $sortValue }
            '<td data-sort-val="{0}">{1}</td>' -f $sortValue, $content
        }
        '<tr>{0}</tr>' -f ($cells -join '')
    }

    $filters = foreach ($filter in @(
        @{ Field = 'Backend'; Key = 'backend'; Label = '后端' }
        @{ Field = 'Category'; Key = 'category'; Label = '类别' }
        @{ Field = 'Status'; Key = 'status'; Label = '状态' }
    )) {
        $values = $Records | ForEach-Object { [string](Get-IUKBenchmarkValue $_ $filter.Field) } |
            Sort-Object -CaseSensitive -Unique
        $options = foreach ($value in $values) {
            $encoded = ConvertTo-IUKHtmlEncoded $value
            $optionLabel = if ($value -eq '') { '（空）' } else { $encoded }
            '<option value="{0}">{1}</option>' -f $encoded, $optionLabel
        }
        '<label>{0}<select data-filter="{1}"><option value="">全部</option>{2}</select></label>' -f
            (ConvertTo-IUKHtmlEncoded $filter.Label), $filter.Key, ($options -join '')
    }
    $detailRows = foreach ($record in $Records) {
        $backend = ConvertTo-IUKHtmlEncoded (Get-IUKBenchmarkValue $record 'Backend')
        $category = ConvertTo-IUKHtmlEncoded (Get-IUKBenchmarkValue $record 'Category')
        $imageFile = ConvertTo-IUKHtmlEncoded (Get-IUKBenchmarkValue $record 'ImageFile')
        $status = Get-IUKBenchmarkValue $record 'Status'
        $statusText = ConvertTo-IUKHtmlEncoded $status
        $statusBadge = Format-IUKBenchmarkStatus $status
        $inputSize = ConvertTo-IUKHtmlEncoded (Get-IUKBenchmarkValue $record 'InputResolution')
        $outputSize = ConvertTo-IUKHtmlEncoded (Get-IUKBenchmarkValue $record 'OutputResolution')
        $alignment = ConvertTo-IUKHtmlEncoded (Get-IUKBenchmarkValue $record 'AlignmentPolicy')
        $metrics = foreach ($field in 'ElapsedMs', 'PsnrY', 'PsnrRgb', 'SsimY') {
            ConvertTo-IUKHtmlEncoded (Format-IUKBenchmarkNumber (Get-IUKBenchmarkValue $record $field))
        }
        $recordError = Get-IUKBenchmarkValue $record 'Error'
        $errorDetails = if (-not [string]::IsNullOrWhiteSpace([string]$recordError)) {
            '<details><summary>错误详情</summary><pre>{0}</pre></details>' -f (ConvertTo-IUKHtmlEncoded $recordError)
        }
        @"
<tr data-backend="$backend" data-category="$category" data-status="$statusText">
  <td>$backend</td><td>$category</td><td>$imageFile</td><td>$inputSize</td><td>$outputSize</td>
  <td>$($metrics[0])</td><td>$($metrics[1])</td><td>$($metrics[2])</td><td>$($metrics[3])</td>
  <td>$alignment</td><td>$statusBadge</td><td>$errorDetails</td>
</tr>
"@
    }

    $recordCountText = ConvertTo-IUKHtmlEncoded $Records.Count
    $html = @"
<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>ImageUpscaleKit 基准评测报告</title>
  <style>
    :root { color-scheme: dark; font: 15px/1.5 system-ui, sans-serif; background: #0b1220; color: #e8eff8; }
    * { box-sizing: border-box; }
    body { margin: 0; }
    main { max-width: 1250px; margin: auto; padding: clamp(1rem, 4vw, 3rem); }
    h1, h2, p { margin: 0; }
    h1 { font-size: clamp(1.55rem, 4vw, 2.4rem); }
    h2 { font-size: 1.2rem; margin-bottom: .8rem; }
    header p { color: #b7c5d8; margin-top: .4rem; overflow-wrap: anywhere; }
    .scale { border-radius: 2rem; padding: .22rem .65rem; background: #163d3b; color: #83f4d2; font-size: .9rem; vertical-align: middle; white-space: nowrap; }
    .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 13rem), 1fr)); gap: .8rem; margin: 1.5rem 0; }
    .cards div, section { padding: 1rem; border: 1px solid #2b3b50; border-radius: .8rem; background: #131f31; }
    .cards dt { color: #b7c5d8; }
    .cards dd { font-size: 1.65rem; font-variant-numeric: tabular-nums; margin: .3rem 0 0; }
    section { margin-top: 1rem; }
    .scroll { overflow-x: auto; }
    svg { display: block; width: 100%; min-width: 560px; }
    .legend { display: flex; flex-wrap: wrap; gap: 1rem; margin-top: .6rem; color: #b7c5d8; }
    .legend span::before { content: ''; display: inline-block; width: .65rem; height: .65rem; border-radius: 50%; margin-right: .4rem; background: #839bb9; }
    .legend .front::before { background: #55e3ba; }
    table { width: 100%; border-collapse: collapse; text-align: left; }
    th, td { border-bottom: 1px solid #2b3b50; padding: .65rem; vertical-align: top; }
    th { color: #bdcbe0; background: #18263a; white-space: nowrap; }
    td { font-variant-numeric: tabular-nums; overflow-wrap: anywhere; }
    tbody tr:hover { background: #1b2a40; }
    #overview td:last-child { white-space: pre-wrap; }
    button, select { font: inherit; color: inherit; }
    th[data-sort-type], th button, summary { cursor: pointer; }
    th button { background: transparent; border: 0; padding: 0; font-weight: inherit; }
    th button::after { content: ' ↕'; color: #92a6c2; }
    th[aria-sort="ascending"] button::after { content: ' ↑'; color: #55e3ba; }
    th[aria-sort="descending"] button::after { content: ' ↓'; color: #55e3ba; }
    .status { display: inline-block; border-radius: 2rem; padding: .12rem .55rem; background: #2a3b52; white-space: nowrap; }
    .status-success { background: #163d3b; color: #83f4d2; }
    .status-failed { background: #552937; color: #ffc1cc; }
    .status-skipped { background: #473b25; color: #ffe0a0; }
    .filters { display: flex; flex-wrap: wrap; align-items: center; gap: .75rem 1rem; margin-bottom: .85rem; }
    .filters label { display: inline-flex; align-items: center; gap: .4rem; color: #b7c5d8; }
    select { max-width: 13rem; padding: .35rem; background: #0b1220; border: 1px solid #617693; border-radius: .35rem; }
    output { color: #b7c5d8; }
    summary { white-space: nowrap; }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; min-width: 12rem; max-width: 30rem; margin: .5rem 0 0; }
    [hidden] { display: none !important; }
  </style>
</head>
<body>
<main>
  <header>
    <h1>ImageUpscaleKit 基准评测报告 <span class="scale">${scaleText}×</span></h1>
    <p>评测时间 $generatedText</p>
    <p>GPU $gpuText</p>
    $manifestHint
  </header>
  <dl class="cards" aria-label="评测摘要">
    <div><dt>总/成功后端数</dt><dd>$backendCountText</dd></div>
    <div><dt>最快连续推理 (ms)</dt><dd>$fastestText</dd></div>
    <div><dt>最高平均 PSNR_Y (dB)</dt><dd>$bestPsnrText</dd></div>
    <div><dt>最高平均 SSIM_Y</dt><dd>$bestSsimText</dd></div>
  </dl>
  <section aria-labelledby="pareto-title">
    <h2 id="pareto-title">速度与画质的 Pareto 前沿</h2>
    <div class="scroll">$svg</div>
    <div class="legend"><span class="front">Pareto 前沿</span><span>被支配的后端</span></div>
  </section>
  <section aria-labelledby="overview-title">
    <h2 id="overview-title">后端总览</h2>
    <div class="scroll">
      <table id="overview" aria-labelledby="overview-title">
        <thead><tr>$($overviewHeaders -join '')</tr></thead>
        <tbody>$($overviewRows -join "`n")</tbody>
      </table>
    </div>
  </section>
  <section aria-labelledby="images-title">
    <h2 id="images-title">逐图评测明细</h2>
    <div class="filters">$($filters -join "`n")<output id="visible-count" aria-live="polite">显示 $recordCountText / $recordCountText 条记录</output></div>
    <div class="scroll">
      <table id="images" aria-labelledby="images-title">
        <thead><tr>
          <th scope="col">后端</th><th scope="col">类别</th><th scope="col">图片</th><th scope="col">输入尺寸</th><th scope="col">输出尺寸</th>
          <th scope="col">耗时 (ms)</th><th scope="col">PSNR_Y</th><th scope="col">PSNR_RGB</th><th scope="col">SSIM_Y</th>
          <th scope="col">对齐策略</th><th scope="col">状态</th><th scope="col">错误</th>
        </tr></thead>
        <tbody>$($detailRows -join "`n")</tbody>
      </table>
    </div>
  </section>
</main>
<script>
  const overview = document.getElementById('overview');
  const overviewBody = overview.tBodies[0];
  const headers = Array.from(overview.querySelectorAll('th[data-sort-type]'));
  const isMissing = (value) => value.trim() === '' || value.trim().toUpperCase() === 'N/A';

  headers.forEach((header) => {
    header.addEventListener('click', () => {
      const ascending = header.getAttribute('aria-sort') !== 'ascending';
      const index = header.cellIndex;
      const numeric = header.dataset.sortType === 'num';
      const rows = Array.from(overviewBody.rows);

      rows.sort((left, right) => {
        const a = left.cells[index].dataset.sortVal;
        const b = right.cells[index].dataset.sortVal;
        if (isMissing(a)) return isMissing(b) ? 0 : 1;
        if (isMissing(b)) return -1;
        const order = numeric ? Number(a) - Number(b) : a.localeCompare(b, 'zh-CN', { numeric: true });
        return ascending ? order : -order;
      });

      headers.forEach((item) => item.removeAttribute('aria-sort'));
      header.setAttribute('aria-sort', ascending ? 'ascending' : 'descending');
      overviewBody.append(...rows);
    });
  });

  const filters = Array.from(document.querySelectorAll('select[data-filter]'));
  const imageRows = Array.from(document.getElementById('images').tBodies[0].rows);
  const visibleCount = document.getElementById('visible-count');

  function applyFilters() {
    let count = 0;
    imageRows.forEach((row) => {
      row.hidden = !filters.every((filter) => filter.selectedIndex === 0 || row.dataset[filter.dataset.filter] === filter.value);
      if (!row.hidden) count++;
    });
    visibleCount.textContent = '显示 ' + count + ' / ' + imageRows.length + ' 条记录';
  }

  filters.forEach((filter) => filter.addEventListener('change', applyFilters));
  applyFilters();
</script>
</body>
</html>
"@

    $parent = Split-Path -LiteralPath $OutputPath
    if ($parent) {
        $parentPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($parent)
        [void][System.IO.Directory]::CreateDirectory($parentPath)
    }
    Set-Content -LiteralPath $OutputPath -Value $html -Encoding utf8NoBOM -ErrorAction Stop
    return $OutputPath
}

function Export-IUKBenchmarkHtmlFromCsv {
    param(
        [Parameter(Mandatory)][string]$CsvPath,
        [Parameter(Mandatory)][string]$OutputPath,
        [int]$Scale = 2,
        [string]$GpuSummary = 'From CSV'
    )

    $rows = @(Import-Csv -LiteralPath $CsvPath -Encoding utf8NoBOM -ErrorAction Stop)
    $metrics = @(
        @{ Source = 'ElapsedMs'; Target = 'WarmAvgMs'; Digits = 1 }
        @{ Source = 'PsnrY'; Target = 'AvgPsnrY'; Digits = 3 }
        @{ Source = 'PsnrRgb'; Target = 'AvgPsnrRgb'; Digits = 3 }
        @{ Source = 'SsimY'; Target = 'AvgSsimY'; Digits = 4 }
    )
    $summaries = foreach ($group in ($rows | Group-Object -Property Backend)) {
        $successful = @($group.Group | Where-Object { (Get-IUKBenchmarkValue $_ 'Status') -eq 'Success' })
        $skipped = @($group.Group | Where-Object { (Get-IUKBenchmarkValue $_ 'Status') -eq 'Skipped' })
        $status = if ($successful.Count -gt 0) {
            "Success ($($successful.Count)/$($group.Count))"
        } elseif ($skipped.Count -eq $group.Count) {
            'Skipped'
        } else {
            'Failed'
        }

        $coldStart = Get-IUKBenchmarkMetricValues $group.Group 'ColdStartMs' | Select-Object -First 1
        $summary = [ordered]@{
            Backend = $group.Name
            Status = $status
            ColdStartMs = $coldStart ?? 'N/A'
            SkipReason = ''
        }
        foreach ($field in 'Model', 'Device', 'ColdStartError', 'ColdStartLog') {
            $summary[$field] = $group.Group | ForEach-Object { [string](Get-IUKBenchmarkValue $_ $field) } |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_ -ne 'N/A' } | Select-Object -First 1
        }
        if ($successful.Count -eq 0) {
            $reason = $group.Group | Where-Object { (Get-IUKBenchmarkValue $_ 'Status') -eq $status } |
                ForEach-Object { [string](Get-IUKBenchmarkValue $_ 'Error') } |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_ -ne 'N/A' } | Select-Object -First 1
            $summary['SkipReason'] = if ($reason) {
                $reason
            } elseif ($status -eq 'Skipped') {
                '已跳过'
            } else {
                '全部测试图均执行失败'
            }
        }
        foreach ($metric in $metrics) {
            $values = @(Get-IUKBenchmarkMetricValues $successful $metric.Source)
            $summary[$metric.Target] = if ($values.Count -gt 0) {
                [math]::Round(($values | Measure-Object -Average).Average, $metric.Digits)
            } else { 'N/A' }
        }
        [pscustomobject]$summary
    }

    return Export-IUKBenchmarkHtmlReport -BackendSummaries $summaries -Records $rows -OutputPath $OutputPath -Scale $Scale -GpuSummary $GpuSummary
}
