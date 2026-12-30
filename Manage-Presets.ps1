#Requires -Version 7.0

[CmdletBinding(DefaultParameterSetName = 'Action')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Action')]
    [ValidateSet('list', 'show', 'save', 'remove', 'export', 'import', 'diff')]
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
    [string]$MdOut = '',
    [Parameter(ParameterSetName = 'Action')]
    [string]$CompareTo = '',
    [Parameter(ParameterSetName = 'Action')]
    [string]$CsvOut = '',
    [Parameter(ParameterSetName = 'Action')]
    [string]$JsonOut = ''
)

$ErrorActionPreference = 'Stop'

function Save-IUKJsonOut([string]$Path, $Object, [int]$Depth = 6) {
    try {
        $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        $parent = [System.IO.Path]::GetDirectoryName($destination)
        if ($parent) {
            $null = [System.IO.Directory]::CreateDirectory($parent)
        }

        $jsonText = ConvertTo-Json -InputObject $Object -Depth $Depth -WarningAction Stop
        [System.IO.File]::WriteAllText($destination, $jsonText, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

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

            if ($CsvOut) {
                try {
                    $csvPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsvOut)
                    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($csvPath))

                    if ($presets.psbase.Count -eq 0) {
                        Set-Content -LiteralPath $csvPath -Value '"Name","Description","Config"' -Encoding utf8NoBOM -ErrorAction Stop
                    } else {
                        $csvRows = foreach ($entry in $presets.GetEnumerator()) {
                            $preset = $entry.Value
                            $columnNames = if ($preset -is [System.Collections.IDictionary]) {
                                $preset.psbase.Keys
                            } else {
                                $preset.PSObject.Properties.Name
                            }

                            $row = [ordered]@{}
                            foreach ($columnName in $columnNames) {
                                $value = $preset.$columnName
                                if ($value -is [System.Management.Automation.PSCustomObject] -or
                                    ($value -is [System.Collections.IEnumerable] -and $value -isnot [string])) {
                                    $value = ConvertTo-Json -InputObject $value -Depth 6 -Compress
                                }
                                $row[$columnName] = $value
                            }
                            [pscustomobject]$row
                        }
                        $csvRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
                    }
                } catch {
                    Write-Error -ErrorRecord $_ -ErrorAction Continue
                }
            }
        }
        'show' {
            Get-IUKPresetByName -StorePath $StorePath -Name $Name
        }
        'diff' {
            if ([string]::IsNullOrWhiteSpace($CompareTo)) {
                throw "Specify -CompareTo for the 'diff' action."
            }

            function ConvertTo-SortedPresetValue($Value) {
                if ($Value -is [System.Collections.IDictionary] -or
                    $Value -is [System.Management.Automation.PSCustomObject]) {
                    $sorted = [System.Collections.Generic.SortedDictionary[string, object]]::new([StringComparer]::Ordinal)
                    if ($Value -is [System.Collections.IDictionary]) {
                        foreach ($key in $Value.psbase.Keys) {
                            $sorted.Add($key, (ConvertTo-SortedPresetValue $Value[$key]))
                        }
                    } else {
                        foreach ($property in $Value.PSObject.Properties) {
                            $sorted.Add($property.Name, (ConvertTo-SortedPresetValue $property.Value))
                        }
                    }
                    return ,$sorted
                }

                if ($Value -is [System.Collections.IList]) {
                    return ,@(foreach ($item in $Value) {
                        ,(ConvertTo-SortedPresetValue $item)
                    })
                }

                return $Value
            }

            $leftPreset = Get-IUKPresetByName -StorePath $StorePath -Name $Name
            if ($null -eq $leftPreset) {
                throw "Preset '$Name' was not found."
            }
            $rightPreset = Get-IUKPresetByName -StorePath $StorePath -Name $CompareTo
            if ($null -eq $rightPreset) {
                throw "Preset '$CompareTo' was not found."
            }

            $leftConfig = ConvertTo-SortedPresetValue $leftPreset.Config
            $rightConfig = ConvertTo-SortedPresetValue $rightPreset.Config
            $keys = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
            $keys.UnionWith([string[]]@($leftConfig.psbase.Keys))
            $keys.UnionWith([string[]]@($rightConfig.psbase.Keys))

            $identical = $true
            $diffs = @(foreach ($key in $keys) {
                $left = $null
                $right = $null
                $leftJson = if ($leftConfig.TryGetValue($key, [ref]$left)) {
                    ConvertTo-Json -InputObject $left -Compress -Depth 100 -WarningAction Stop
                }
                $rightJson = if ($rightConfig.TryGetValue($key, [ref]$right)) {
                    ConvertTo-Json -InputObject $right -Compress -Depth 100 -WarningAction Stop
                }
                $changed = -not [StringComparer]::Ordinal.Equals($leftJson, $rightJson)
                if ($changed) {
                    $identical = $false
                }

                [pscustomobject]@{
                    Key = $key
                    Left = if ($left -is [string]) { $left } else { $leftJson }
                    Right = if ($right -is [string]) { $right } else { $rightJson }
                    Changed = $changed
                }
            })

            if ($CsvOut) {
                try {
                    $csvPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsvOut)
                    $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($csvPath))

                    if ($diffs.Count -eq 0) {
                        Set-Content -LiteralPath $csvPath -Value '"Field","Left","Right","Changed"' -Encoding utf8NoBOM -ErrorAction Stop
                    } else {
                        $csvRows = foreach ($diff in $diffs) {
                            $leftValue = $null
                            $rightValue = $null
                            $null = $leftConfig.TryGetValue($diff.Key, [ref]$leftValue)
                            $null = $rightConfig.TryGetValue($diff.Key, [ref]$rightValue)

                            [pscustomobject]@{
                                Field = $diff.Key
                                Left = if ($leftValue -is [System.Collections.IDictionary] -or $leftValue -is [System.Collections.IList]) {
                                    ConvertTo-Json -InputObject $leftValue -Depth 6 -Compress -WarningAction SilentlyContinue -ErrorAction Stop
                                } else {
                                    $diff.Left
                                }
                                Right = if ($rightValue -is [System.Collections.IDictionary] -or $rightValue -is [System.Collections.IList]) {
                                    ConvertTo-Json -InputObject $rightValue -Depth 6 -Compress -WarningAction SilentlyContinue -ErrorAction Stop
                                } else {
                                    $diff.Right
                                }
                                Changed = $diff.Changed
                            }
                        }
                        $csvRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
                    }
                } catch {
                    Write-Error -ErrorRecord $_ -ErrorAction Continue
                }
            }

            [pscustomobject]@{
                Name = $Name
                CompareTo = $CompareTo
                Identical = $identical
                Diffs = $diffs
            }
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
                'diff' {
                    '| Key | {0} | {1} | Changed |' -f (ConvertTo-MarkdownText $result.Name),
                        (ConvertTo-MarkdownText $result.CompareTo)
                    '| --- | --- | --- | --- |'
                    foreach ($diff in $result.Diffs) {
                        '| {0} | {1} | {2} | {3} |' -f (ConvertTo-MarkdownText $diff.Key),
                            (ConvertTo-MarkdownText ($diff.Left ?? '(missing)')),
                            (ConvertTo-MarkdownText ($diff.Right ?? '(missing)')),
                            $diff.Changed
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

    if ($Json -or $JsonOut) {
        $jsonResult = $result
        if ($Action -eq 'list') {
            $jsonResult = @($result)
        }

        if ($JsonOut -and $Action -in @('list', 'show', 'diff')) {
            Save-IUKJsonOut -Path $JsonOut -Object $jsonResult -Depth 100
        }
    }

    if ($Json) {
        ConvertTo-Json -InputObject $jsonResult -Depth 100 -WarningAction Stop
    } else {
        switch ($Action) {
            'list' {
                $result | Format-Table Name, @{ Label = 'Engine'; Expression = { $_.Config.engine } }, Description
            }
            'show' {
                $result | Format-List Name, Description
                ConvertTo-Json -InputObject $result.Config -Depth 100 -WarningAction Stop
            }
            'diff' {
                $result | Format-List Name, CompareTo, Identical
                $result.Diffs | Format-Table -Wrap -Property Key,
                    @{ Label = $result.Name; Expression = { $_.Left ?? '(missing)' } },
                    @{ Label = $result.CompareTo; Expression = { $_.Right ?? '(missing)' } },
                    Changed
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
