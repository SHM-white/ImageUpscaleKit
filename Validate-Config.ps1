#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$Path = (Join-Path $PSScriptRoot 'config.json'),
    [switch]$CheckFiles,
    [switch]$Json,
    [string]$MdOut
)

. (Join-Path $PSScriptRoot 'src\ConfigValidator.ps1')

$result = Test-IUKConfigFile -Path $Path -CheckFiles:$CheckFiles
$status = if ($result.Ok) { 'OK' } else { 'FAIL' }
$engine = if ($result.Engine) { $result.Engine } else { 'unknown' }
if ($Json) {
    ConvertTo-Json -InputObject $result -Depth 6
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

exit $(if ($result.Ok) { 0 } else { 1 })
