#Requires -Version 7.0

function Import-IUKRunLogEntries {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    switch ([System.IO.Path]::GetExtension($Path)) {
        '.csv' {
            Import-Csv -LiteralPath $Path -ErrorAction Stop
        }
        '.json' {
            $json = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
            if (-not [string]::IsNullOrWhiteSpace($json)) {
                $entries = ConvertFrom-Json -InputObject $json -NoEnumerate -ErrorAction Stop
                foreach ($entry in $entries) {
                    if ($null -ne $entry) { $entry }
                }
            }
        }
        default {
            throw "Unsupported run log format for '$Path'. Use a .csv or .json file."
        }
    }
}

function Get-IUKRunLogField {
    param([object]$Entry, [string[]]$Names)

    foreach ($name in $Names) {
        $value = if ($Entry -is [System.Collections.IDictionary]) {
            $Entry[$name]
        } else {
            $property = $Entry.PSObject.Properties[$name]
            if ($null -ne $property) { $property.Value }
        }

        if (-not [string]::IsNullOrWhiteSpace([string]$value)) {
            return $value
        }
    }
}

function ConvertTo-IUKRunLogNumber {
    param([object]$Value)

    $number = 0.0
    $style = [System.Globalization.NumberStyles]::Float
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    if ([double]::TryParse([string]$Value, $style, $culture, [ref]$number) -and
        [double]::IsFinite($number) -and $number -ge 0) {
        return $number
    }
}

function Get-IUKRunLogFailureCategory {
    param([string]$Message)

    $normalized = ($Message -replace '[_-]', ' ') -replace '\s+', ' '
    switch -Regex ($normalized) {
        '\b(?:timeout\w*|timed? out|deadline exceeded)\b' { return 'timeout' }
        '\b(?:oom|memory|outofmemory\w*|memoryerror)\b' { return 'oom' }
        '\bcuda\b.*\bxpu\b|\bxpu\b.*\bcuda\b' { return 'cuda_on_xpu' }
        '\b(?:(?:missing|unknown) (?:required )?nodes?|nodes?\b.*\b(?:missing|not found|does not exist))\b' {
            return 'missing_node'
        }
        '\b(?:missing (?:input |output )?files?|files?\b.*\b(?:missing|not found|does not exist)|no such file|(?:file|directory)notfound\w*|(?:cannot|could not) find (?:the )?(?:file|path)|enoent)\b' {
            return 'missing_file'
        }
        '\b(?:i/o|io(?:error|exception)?|input/output|disk|file ?system|eio|eacces|enospc|access (?:is )?denied|permission denied|failed to (?:read|write))\b' {
            return 'io'
        }
        default { return 'other' }
    }
}

function Get-IUKRunLogSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$Entries
    )

    $total = $succeeded = $failed = $skipped = 0
    $durations = [System.Collections.Generic.List[double]]::new()
    $throughputCount = 0
    $throughputSum = 0.0
    $taxonomy = [ordered]@{}
    $durationFields = @('DurationMs', 'ElapsedMs', 'DurationSec')
    $errorFields = @('ErrorCode', 'ErrorType', 'Error', 'ErrorMessage', 'FailureReason', 'Reason', 'Message')

    foreach ($entry in $Entries) {
        if ($null -eq $entry) { continue }
        $total++

        $status = Get-IUKRunLogField -Entry $entry -Names Status, Outcome, Result, Success, Succeeded
        switch -Regex (([string]$status).Trim()) {
            '^(succeeded|success|completed|ok|true)$' { $succeeded++ }
            '^(skip|skipped)$' { $skipped++ }
            '^(failed|failure|error|false)$' {
                $failed++
                $messages = foreach ($name in $errorFields) {
                    Get-IUKRunLogField -Entry $entry -Names $name
                }
                $category = Get-IUKRunLogFailureCategory -Message ($messages -join ' ')
                if (-not $taxonomy.Contains($category)) { $taxonomy[$category] = 0 }
                $taxonomy[$category]++
            }
        }

        foreach ($name in $durationFields) {
            $value = Get-IUKRunLogField -Entry $entry -Names $name
            $duration = ConvertTo-IUKRunLogNumber -Value $value
            if ($null -eq $duration) { continue }
            if ($name -eq 'DurationSec') { $duration *= 1000 }
            if ([double]::IsFinite($duration)) {
                $durations.Add($duration)
                break
            }
        }

        $value = Get-IUKRunLogField -Entry $entry -Names MegapixelsPerSec
        $throughput = ConvertTo-IUKRunLogNumber -Value $value
        if ($null -ne $throughput) {
            $throughputSum += $throughput
            $throughputCount++
        }
    }

    $p50 = $p95 = $max = 0.0
    if ($durations.Count -gt 0) {
        # Nearest-rank percentiles select an observed duration.
        $durations.Sort()
        $p50 = $durations[([int][Math]::Ceiling($durations.Count * 0.50) - 1)]
        $p95 = $durations[([int][Math]::Ceiling($durations.Count * 0.95) - 1)]
        $max = $durations[$durations.Count - 1]
    }

    [pscustomobject]@{
        Total              = $total
        Succeeded          = $succeeded
        Failed             = $failed
        Skipped            = $skipped
        SuccessRatePct     = if ($total -gt 0) { 100.0 * $succeeded / $total } else { 0.0 }
        FailureRatePct     = if ($total -gt 0) { 100.0 * $failed / $total } else { 0.0 }
        P50DurationMs      = $p50
        P95DurationMs      = $p95
        MaxDurationMs      = $max
        AvgMegapixelsPerSec = if ($throughputCount -gt 0) { $throughputSum / $throughputCount }
        FailureTaxonomy    = $taxonomy
    }
}

function Format-IUKRunLogMarkdown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Summary
    )

    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $average = if ($null -eq $Summary.AvgMegapixelsPerSec) {
        'N/A'
    } else {
        $Summary.AvgMegapixelsPerSec.ToString('0.##', $culture)
    }

    $lines = @(
        '# Run Log Summary'
        ''
        '| Metric | Value |'
        '| --- | ---: |'
        "| Total | $($Summary.Total) |"
        "| Succeeded | $($Summary.Succeeded) |"
        "| Failed | $($Summary.Failed) |"
        "| Skipped | $($Summary.Skipped) |"
        "| Success rate | $($Summary.SuccessRatePct.ToString('0.00', $culture))% |"
        "| Failure rate | $($Summary.FailureRatePct.ToString('0.00', $culture))% |"
        "| P50 duration (ms) | $($Summary.P50DurationMs.ToString('0.##', $culture)) |"
        "| P95 duration (ms) | $($Summary.P95DurationMs.ToString('0.##', $culture)) |"
        "| Max duration (ms) | $($Summary.MaxDurationMs.ToString('0.##', $culture)) |"
        "| Average megapixels/sec | $average |"
        ''
        '## Failure Taxonomy'
        ''
        if ($Summary.FailureTaxonomy.Count -eq 0) {
            'No failures.'
        } else {
            '| Category | Count |'
            '| --- | ---: |'
            foreach ($category in ($Summary.FailureTaxonomy.Keys | Sort-Object)) {
                "| $category | $($Summary.FailureTaxonomy[$category]) |"
            }
        }
    )

    $lines -join [Environment]::NewLine
}
