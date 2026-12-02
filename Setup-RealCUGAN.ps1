param([string]$LocalArchive)

. (Join-Path $PSScriptRoot 'SetupHelpers.ps1')
Install-IUKEngine -Engine realcugan -LocalArchive $LocalArchive
