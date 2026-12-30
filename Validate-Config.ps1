#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$Path = (Join-Path $PSScriptRoot 'config.json'),
    [switch]$CheckFiles,
    [switch]$Json,
    [string]$MdOut,
    [string]$CsvOut = '',
    [string]$JsonOut = ''
)

. (Join-Path $PSScriptRoot 'src\ConfigValidator.ps1')

$result = Test-IUKConfigFile -Path $Path -CheckFiles:$CheckFiles
$status = if ($result.Ok) { 'OK' } else { 'FAIL' }
$engine = if ($result.Engine) { $result.Engine } else { 'unknown' }
if ($Json -or $JsonOut) {
    $jsonText = ConvertTo-Json -InputObject $result -Depth 6
}

if ($Json) {
    Write-Output $jsonText
} else {
    Write-Output "$status (engine $engine)"
    foreach ($message in $result.Warnings) {
        Write-Warning $message
    }
    foreach ($message in $result.Errors) {
        Write-Output "Error - $message"
    }
}

if ($MdOut) {
    try {
        $provider = $null
        $drive = $null
        $reportPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MdOut, [ref]$provider, [ref]$drive)
        if ($provider.Name -ne 'FileSystem') { throw 'The report path must be on the filesystem.' }

        $report = @(
            '# Configuration validation'
            ''
            "**Result:** $status (engine $engine)"
            ('**Config:** `{0}`' -f $Path)
            "**Errors:** $($result.Errors.Count) | **Warnings:** $($result.Warnings.Count)"
            ''
            foreach ($message in $result.Errors) { "- **Error:** $message" }
            foreach ($message in $result.Warnings) { "- **Warning:** $message" }
        )
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($reportPath))
        [IO.File]::WriteAllLines($reportPath, [string[]]$report, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Verbose "Could not write Markdown report '$MdOut': $($_.Exception.Message)"
    }
}

if ($CsvOut) {
    try {
        $csvPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsvOut)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($csvPath))

        $rows = @(
            foreach ($message in $result.Errors) {
                [pscustomobject]@{
                    severity = 'error'
                    message = $message
                    engine = $engine
                    path = $Path
                    ok = $result.Ok
                }
            }
            foreach ($message in $result.Warnings) {
                [pscustomobject]@{
                    severity = 'warning'
                    message = $message
                    engine = $engine
                    path = $Path
                    ok = $result.Ok
                }
            }
        )
        if ($rows.Count -eq 0) {
            Set-Content -LiteralPath $csvPath -Value '"severity","message","engine","path","ok"' -Encoding utf8NoBOM -ErrorAction Stop
        } else {
            $rows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
        }
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

if ($JsonOut) {
    try {
        $jsonPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
        $jsonDirectory = [IO.Path]::GetDirectoryName($jsonPath)
        if ($jsonDirectory) {
            [void][IO.Directory]::CreateDirectory($jsonDirectory)
        }
        [IO.File]::WriteAllText($jsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Verbose "Could not write JSON report '$JsonOut': $($_.Exception.Message)"
    }
}

exit $(if ($result.Ok) { 0 } else { 1 })
