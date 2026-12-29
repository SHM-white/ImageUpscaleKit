if (-not (Get-Command ConvertTo-IUKNullableDouble -CommandType Function -ErrorAction SilentlyContinue)) {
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
}

if (-not (Get-Command ConvertTo-IUKHtmlEncoded -CommandType Function -ErrorAction SilentlyContinue)) {
    function ConvertTo-IUKHtmlEncoded([object]$Value) {
        if ($null -eq $Value) { return '' }
        return [System.Net.WebUtility]::HtmlEncode([string]$Value)
    }
}

if (-not (Get-Command Get-IUKBenchmarkValue -CommandType Function -ErrorAction SilentlyContinue)) {
    function Get-IUKBenchmarkValue([object]$Row, [string]$Field) {
        if ($Row -is [System.Collections.IDictionary]) { return $Row[$Field] }
        if ($null -ne $Row) {
            $property = $Row.PSObject.Properties[$Field]
            if ($null -ne $property) { return $property.Value }
        }
    }
}

function Import-IUKBenchmarkRows {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    switch ([System.IO.Path]::GetExtension($Path)) {
        '.csv' { Import-Csv -LiteralPath $Path -ErrorAction Stop }
        '.json' {
            $json = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
            $rows = ConvertFrom-Json -InputObject $json -NoEnumerate -ErrorAction Stop
            foreach ($row in $rows) { $row }
        }
        default { throw "Unsupported benchmark file '$Path'. Expected .csv or .json." }
    }
}

function Get-IUKBenchmarkDiffEntry([object]$Row) {
    $backend = ''
    foreach ($field in 'Backend', 'Engine', 'Name', 'Case') {
        $raw = Get-IUKBenchmarkValue $Row $field
        if ($null -eq $raw) { continue }
        $backend = ([string]$raw).Trim()
        if ($backend) { break }
    }
    $scale = Get-IUKBenchmarkValue $Row 'Scale'
    $scaleText = if ($null -eq $scale) { '' } else { ([string]$scale).Trim() }
    $key = if ($backend) { '{0}:{1}{2}' -f $backend.Length, $backend, $scaleText }
    return [pscustomobject]@{ Backend = $backend; Scale = $scale; Key = $key; Row = $Row; Matched = $false }
}

function Compare-IUKBenchmarkRuns {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$BaselineRows,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$CandidateRows,
        [ValidateScript({ [double]::IsFinite($_) -and $_ -ge 0 })][double]$LatencyTolerancePct = 10.0,
        [ValidateScript({ [double]::IsFinite($_) -and $_ -ge 0 })][double]$PsnrToleranceDb = 0.2
    )

    $candidateByKey = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.Queue[object]]]::new(
        [StringComparer]::OrdinalIgnoreCase
    )
    $candidateEntries = @(foreach ($row in $CandidateRows) {
        $entry = Get-IUKBenchmarkDiffEntry $row
        if ($entry.Key) {
            if (-not $candidateByKey.ContainsKey($entry.Key)) {
                $candidateByKey.Add($entry.Key, [System.Collections.Generic.Queue[object]]::new())
            }
            # Pair repeated keys in the order they appear in each run.
            $candidateByKey[$entry.Key].Enqueue($entry)
        }
        $entry
    })

    $onlyInBaseline = [System.Collections.Generic.List[object]]::new()
    $regressedCount = 0
    $improvedCount = 0
    $matched = @(foreach ($row in $BaselineRows) {
        $baseline = Get-IUKBenchmarkDiffEntry $row
        if (-not $baseline.Key -or -not $candidateByKey.ContainsKey($baseline.Key) -or
            $candidateByKey[$baseline.Key].Count -eq 0) {
            $onlyInBaseline.Add($row)
            continue
        }
        $candidate = $candidateByKey[$baseline.Key].Dequeue()
        $candidate.Matched = $true

        $baselineMs = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $row 'WarmAvgMs')
        $candidateMs = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $candidate.Row 'WarmAvgMs')
        $baselineRate = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $row 'MegapixelsPerSec')
        $candidateRate = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $candidate.Row 'MegapixelsPerSec')
        $baselinePsnr = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $row 'AvgPsnrY')
        $candidatePsnr = ConvertTo-IUKNullableDouble (Get-IUKBenchmarkValue $candidate.Row 'AvgPsnrY')

        $latencyDelta = $null
        $latencyDeltaPct = $null
        $speedup = $null
        $latencyRegressed = $false
        $latencyImproved = $false
        if ($null -ne $baselineMs -and $null -ne $candidateMs -and $baselineMs -ge 0 -and $candidateMs -ge 0) {
            $latencyDelta = $candidateMs - $baselineMs
            if ($baselineMs -gt 0) { $latencyDeltaPct = ($latencyDelta / $baselineMs) * 100 }
            if ($candidateMs -gt 0) { $speedup = $baselineMs / $candidateMs }
            $latencyMargin = $baselineMs * ($LatencyTolerancePct / 100)
            $latencyRegressed = $candidateMs -gt ($baselineMs + $latencyMargin)
            $latencyImproved = $candidateMs -lt ($baselineMs - $latencyMargin)
        }

        $rateDelta = if ($null -ne $baselineRate -and $null -ne $candidateRate) { $candidateRate - $baselineRate }
        $psnrDelta = $null
        $psnrRegressed = $false
        $psnrImproved = $false
        if ($null -ne $baselinePsnr -and $null -ne $candidatePsnr) {
            $psnrDelta = $candidatePsnr - $baselinePsnr
            $psnrRegressed = $candidatePsnr -lt ($baselinePsnr - $PsnrToleranceDb)
            $psnrImproved = $candidatePsnr -gt ($baselinePsnr + $PsnrToleranceDb)
        }

        $status = 'unchanged'
        if ($latencyRegressed -or $psnrRegressed) {
            $status = 'regressed'
            $regressedCount++
        } elseif ($latencyImproved -or $psnrImproved) {
            $status = 'improved'
            $improvedCount++
        }

        [pscustomobject]@{
            Backend = $baseline.Backend
            Scale = $baseline.Scale
            Baseline = $row
            Candidate = $candidate.Row
            WarmAvgMsDelta = $latencyDelta
            WarmAvgMsDeltaPct = $latencyDeltaPct
            Speedup = $speedup
            MegapixelsPerSecDelta = $rateDelta
            AvgPsnrYDelta = $psnrDelta
            Status = $status
        }
    })

    return [pscustomobject]@{
        Matched = $matched
        OnlyInBaseline = $onlyInBaseline.ToArray()
        OnlyInCandidate = @(foreach ($entry in $candidateEntries) { if (-not $entry.Matched) { $entry.Row } })
        RegressedCount = $regressedCount
        ImprovedCount = $improvedCount
        HasRegression = $regressedCount -gt 0
    }
}

function Get-IUKBenchmarkDiffSections([object]$Diff) {
    [pscustomobject]@{
        Title = 'Matched'
        Columns = [ordered]@{
            Backend = 'Backend'
            Scale = 'Scale'
            WarmAvgMsDelta = 'Latency delta (ms)'
            WarmAvgMsDeltaPct = 'Latency delta (%)'
            Speedup = 'Speedup'
            MegapixelsPerSecDelta = 'Throughput delta (MP/s)'
            AvgPsnrYDelta = 'PSNR delta (dB)'
            Status = 'Status'
        }
        Rows = $Diff.Matched
    }

    foreach ($side in @(
        @{ Title = 'Only in baseline'; Rows = $Diff.OnlyInBaseline }
        @{ Title = 'Only in candidate'; Rows = $Diff.OnlyInCandidate }
    )) {
        [pscustomobject]@{
            Title = $side.Title
            Columns = [ordered]@{ Backend = 'Backend'; Scale = 'Scale' }
            Rows = @(foreach ($row in $side.Rows) { Get-IUKBenchmarkDiffEntry $row })
        }
    }
}

function Format-IUKBenchmarkDiffValue([object]$Value) {
    if ($null -eq $Value) { return 'N/A' }
    if ($Value -is [double]) { return $Value.ToString('G6', [Globalization.CultureInfo]::InvariantCulture) }
    return [string]$Value
}

function Format-IUKBenchmarkDiffMarkdown {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Diff)

    $lines = @(
        '# Benchmark diff'
        ''
        'Improved {0} · Regressed {1}' -f $Diff.ImprovedCount, $Diff.RegressedCount
        foreach ($section in (Get-IUKBenchmarkDiffSections $Diff)) {
            ''
            '## {0}' -f $section.Title
            ''
            if ($section.Rows.Count -eq 0) {
                '_None._'
                continue
            }
            '| ' + ($section.Columns.Values -join ' | ') + ' |'
            '| ' + ((@('---') * $section.Columns.Count) -join ' | ') + ' |'
            foreach ($row in $section.Rows) {
                $cells = foreach ($field in $section.Columns.Keys) {
                    $value = Format-IUKBenchmarkDiffValue (Get-IUKBenchmarkValue $row $field)
                    $encoded = ConvertTo-IUKHtmlEncoded $value
                    $encoded.Replace('\', '\\').Replace('|', '\|') -replace '[\r\n]+', ' '
                }
                '| ' + ($cells -join ' | ') + ' |'
            }
        }
    )

    return $lines -join "`n"
}

function Format-IUKBenchmarkDiffHtml {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Diff)

    $sections = foreach ($section in (Get-IUKBenchmarkDiffSections $Diff)) {
        $title = ConvertTo-IUKHtmlEncoded $section.Title
        '<section><h2>{0}</h2>' -f $title
        if ($section.Rows.Count -eq 0) {
            '<p>None.</p></section>'
            continue
        }
        $headers = foreach ($label in $section.Columns.Values) {
            '<th scope="col">{0}</th>' -f (ConvertTo-IUKHtmlEncoded $label)
        }
        '<table><thead><tr>{0}</tr></thead><tbody>' -f ($headers -join '')
        foreach ($row in $section.Rows) {
            $cells = foreach ($field in $section.Columns.Keys) {
                $value = Format-IUKBenchmarkDiffValue (Get-IUKBenchmarkValue $row $field)
                '<td>{0}</td>' -f (ConvertTo-IUKHtmlEncoded $value)
            }
            '<tr>{0}</tr>' -f ($cells -join '')
        }
        '</tbody></table></section>'
    }
    $improved = ConvertTo-IUKHtmlEncoded $Diff.ImprovedCount
    $regressed = ConvertTo-IUKHtmlEncoded $Diff.RegressedCount

    return @"
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Benchmark diff</title></head>
<body>
<main>
<h1>Benchmark diff</h1>
<p>Improved $improved · Regressed $regressed</p>
$($sections -join "`n")
</main>
</body>
</html>
"@
}
