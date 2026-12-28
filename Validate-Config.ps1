#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$Path = (Join-Path $PSScriptRoot 'config.json'),
    [switch]$CheckFiles,
    [switch]$Json
)

. (Join-Path $PSScriptRoot 'src\ConfigValidator.ps1')

$result = Test-IUKConfigFile -Path $Path -CheckFiles:$CheckFiles
if ($Json) {
    ConvertTo-Json -InputObject $result -Depth 6
} else {
    $status = if ($result.Ok) { 'OK' } else { 'FAIL' }
    $engine = if ($result.Engine) { $result.Engine } else { 'unknown' }
    Write-Output "$status (engine $engine)"
    foreach ($message in $result.Warnings) {
        Write-Warning $message
    }
    foreach ($message in $result.Errors) {
        Write-Output "Error - $message"
    }
}

exit $(if ($result.Ok) { 0 } else { 1 })
