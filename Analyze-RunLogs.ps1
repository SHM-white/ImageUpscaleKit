#Requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Path,

    [string]$MdOut = '',
    [switch]$Json,
    [double]$MaxFailureRatePct = 100.0,
    [string]$CsvOut = '',
    [string]$JsonOut = ''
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

if ($CsvOut) {
    try {
        $csvPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsvOut)
        $csvParent = [System.IO.Path]::GetDirectoryName($csvPath)
        [void][System.IO.Directory]::CreateDirectory($csvParent)

        $columns = @($entries | ForEach-Object { $_.PSObject.Properties.Name } | Select-Object -Unique)
        $entries | ForEach-Object {
            $row = [ordered]@{}
            foreach ($name in $columns) {
                $row[$name] = $null
                $property = $_.PSObject.Properties[$name]
                if ($null -eq $property) { continue }

                $value = $property.Value
                if ($value -is [System.Collections.IDictionary] -or
                    $value -is [System.Management.Automation.PSCustomObject] -or
                    $value -is [array]) {
                    $value = ConvertTo-Json -InputObject $value -Depth 4 -Compress -WarningAction SilentlyContinue -ErrorAction Stop
                }
                $row[$name] = $value
            }
            [pscustomobject]$row
        } | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

if ($Json -or $JsonOut) {
    $jsonText = $summary | ConvertTo-Json -Depth 4
}

if ($JsonOut) {
    try {
        $jsonPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
        $jsonParent = [System.IO.Path]::GetDirectoryName($jsonPath)
        if ($jsonParent) {
            [void][System.IO.Directory]::CreateDirectory($jsonParent)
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

if ($summary.FailureRatePct -gt $MaxFailureRatePct) { exit 1 }
exit 0
