#Requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('list', 'show', 'save', 'remove', 'export', 'import')]
    [string]$Action,
    [string]$Name,
    [string]$Path,
    [string]$Description = '',
    [string]$StorePath = (Join-Path $PSScriptRoot 'presets.json'),
    [switch]$Json
)

$ErrorActionPreference = 'Stop'

try {
    . (Join-Path $PSScriptRoot 'src/PresetProfiles.ps1')

    if ($Action -ne 'list' -and [string]::IsNullOrWhiteSpace($Name)) {
        throw "Specify -Name for the '$Action' action."
    }

    if ($Action -in @('save', 'export', 'import') -and [string]::IsNullOrWhiteSpace($Path)) {
        throw "Specify -Path for the '$Action' action."
    }

    $result = switch ($Action) {
        'list' {
            $presets = Get-IUKPresetStore -StorePath $StorePath
            foreach ($entry in $presets.GetEnumerator()) {
                $entry.Value
            }
        }
        'show' {
            Get-IUKPresetByName -StorePath $StorePath -Name $Name
        }
        { $_ -in @('save', 'import') } {
            Import-IUKPreset -StorePath $StorePath -Name $Name -InPath $Path -Description $Description
        }
        'remove' {
            if (-not (Remove-IUKPreset -StorePath $StorePath -Name $Name)) {
                throw "Custom preset '$Name' was not found."
            }

            [pscustomobject]@{ Name = $Name; Removed = $true }
        }
        'export' {
            Export-IUKPreset -StorePath $StorePath -Name $Name -OutPath $Path
            [pscustomobject]@{ Name = $Name; Path = $Path }
        }
    }

    if ($Json) {
        if ($Action -eq 'list') {
            $result = @($result)
        }

        ConvertTo-Json -InputObject $result -Depth 100 -WarningAction Stop
    } else {
        switch ($Action) {
            'list' {
                $result | Format-Table Name, @{ Label = 'Engine'; Expression = { $_.Config.engine } }, Description
            }
            'show' {
                $result | Format-List Name, Description
                ConvertTo-Json -InputObject $result.Config -Depth 100 -WarningAction Stop
            }
            'save' { "Saved preset '$($result.Name)'." }
            'remove' { "Removed custom preset '$($result.Name)'." }
            'export' { "Exported preset '$($result.Name)' to '$($result.Path)'." }
            'import' { "Imported preset '$($result.Name)'." }
        }
    }

    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
