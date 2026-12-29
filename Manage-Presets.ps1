#Requires -Version 7.0

[CmdletBinding(DefaultParameterSetName = 'Action')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Action')]
    [ValidateSet('list', 'show', 'save', 'remove', 'export', 'import')]
    [string]$Action,
    [Parameter(ParameterSetName = 'Action')]
    [string]$Name,
    [Parameter(ParameterSetName = 'Action')]
    [string]$Path,
    [Parameter(ParameterSetName = 'Action')]
    [string]$Description = '',
    [string]$StorePath = (Join-Path $PSScriptRoot 'presets.json'),
    [Parameter(ParameterSetName = 'Action')]
    [switch]$Json,
    [Parameter(Mandatory, ParameterSetName = 'ExportJson')]
    [string]$ExportJson = '',
    [Parameter(Mandatory, ParameterSetName = 'ImportJson')]
    [string]$ImportJson = '',
    [Parameter(ParameterSetName = 'Action')]
    [string]$MdOut = ''
)

$ErrorActionPreference = 'Stop'

try {
    . (Join-Path $PSScriptRoot 'src/PresetProfiles.ps1')

    if ($PSCmdlet.ParameterSetName -eq 'ExportJson') {
        $storeJson = if (Test-Path -LiteralPath $StorePath) {
            Get-Content -LiteralPath $StorePath -Raw
        } else {
            '{}'
        }

        $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ExportJson)
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($destination))
        [System.IO.File]::WriteAllText($destination, $storeJson, [System.Text.UTF8Encoding]::new($false))
        "Exported preset store to '$ExportJson'."
        exit 0
    }

    if ($PSCmdlet.ParameterSetName -eq 'ImportJson') {
        if (-not (Test-Path -LiteralPath $ImportJson -PathType Leaf)) {
            throw "Preset file '$ImportJson' was not found."
        }

        $presets = Get-Content -LiteralPath $ImportJson -Raw |
            ConvertFrom-Json -AsHashtable -NoEnumerate
        if ($presets -isnot [System.Collections.IDictionary]) {
            throw "Preset file '$ImportJson' must contain a JSON object keyed by preset name."
        }

        foreach ($entry in $presets.GetEnumerator()) {
            if ($entry.Key -cnotmatch '\A[A-Za-z0-9_-]+\z') {
                throw "Invalid preset name '$($entry.Key)'. Preset names may contain only ASCII letters, digits, underscores, and hyphens."
            }
            if ($entry.Value -isnot [System.Collections.IDictionary] -or
                $entry.Value['Config'] -isnot [System.Collections.IDictionary]) {
                throw "Preset '$($entry.Key)' must contain a Config object."
            }
        }

        $importedCount = 0
        foreach ($entry in $presets.GetEnumerator()) {
            $preset = $entry.Value
            $null = Save-IUKPreset -StorePath $StorePath -Name $entry.Key -Config $preset['Config'] -Description ([string]$preset['Description'])
            $importedCount++
        }

        "Imported $importedCount preset(s) from '$ImportJson'."
        exit 0
    }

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

    if ($MdOut) {
        function ConvertTo-MarkdownText([string]$Value) {
            $Value -replace '[\\`*_\[\]<>|&~$]', '\$&' -replace '\r\n?|\n', ' '
        }

        $markdown = @(
            "# Presets ($Action)"
            ''
            switch ($Action) {
                'list' {
                    if ($null -eq $result) {
                        'No presets found.'
                    } else {
                        '| Name | Engine | Description |'
                        '| --- | --- | --- |'
                        foreach ($preset in $result) {
                            '| {0} | {1} | {2} |' -f (ConvertTo-MarkdownText $preset.Name),
                                (ConvertTo-MarkdownText $preset.Config.engine),
                                (ConvertTo-MarkdownText $preset.Description)
                        }
                    }
                }
                { $_ -in @('show', 'save', 'import') } {
                    '| Field | Value |'
                    '| --- | --- |'
                    "| Name | $(ConvertTo-MarkdownText $result.Name) |"
                    "| Description | $(ConvertTo-MarkdownText $result.Description) |"
                    ''
                    '## Configuration'
                    ''
                    '```json'
                    ConvertTo-Json -InputObject $result.Config -Depth 100 -WarningAction Stop
                    '```'
                }
                'remove' { "Removed custom preset $(ConvertTo-MarkdownText $result.Name)." }
                'export' {
                    "Exported preset $(ConvertTo-MarkdownText $result.Name) to $(ConvertTo-MarkdownText $result.Path)."
                }
            }
        ) -join [Environment]::NewLine

        $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MdOut)
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($destination))
        Set-Content -LiteralPath $MdOut -Value $markdown -Encoding utf8NoBOM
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
