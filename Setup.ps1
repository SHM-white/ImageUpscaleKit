param([ValidateSet('all','ncnn','anime4kcpp','magpie','realcugan')] [string]$Engine = 'all')

$ErrorActionPreference = 'Stop'
$installers = [ordered]@{
    ncnn = 'Setup-RealESRGAN.ps1'
    anime4kcpp = 'Setup-Anime4KCPP.ps1'
    magpie = 'Setup-Magpie.ps1'
    realcugan = 'Setup-RealCUGAN.ps1'
}
$engines = if ($Engine -eq 'all') { $installers.Keys } else { $Engine }
$results = foreach ($name in $engines) {
    try {
        & (Join-Path $PSScriptRoot $installers[$name])
        [pscustomobject]@{ Engine = $name; Status = 'Installed'; Detail = '' }
    } catch {
        [pscustomobject]@{ Engine = $name; Status = 'Failed'; Detail = $_.Exception.Message }
    }
}
$results | Format-Table -AutoSize -Wrap | Out-Host
$failed = @($results | Where-Object Status -eq 'Failed')
if ($failed.Count) { throw "Setup failed for: $($failed.Engine -join ', '). See the installation summary above." }
