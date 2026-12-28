function Test-IUKConfigObject {
    param(
        [Parameter(Mandatory)][object]$Config,
        [string]$BaseDir = '',
        [switch]$CheckFiles
    )

    function Get-ConfigField($Object, [string]$Name, $DefaultValue) {
        if ($Object -is [System.Collections.IDictionary]) {
            if ($Object.Contains($Name)) { return ,$Object[$Name] }
        } elseif ($null -ne $Object) {
            $property = $Object.PSObject.Properties[$Name]
            if ($null -ne $property) { return ,$property.Value }
        }
        return ,$DefaultValue
    }

    function Test-ConfigInteger($Value, [int]$Minimum) {
        $isInteger = $Value -is [int] -or $Value -is [long] -or
            $Value -is [uint] -or $Value -is [ulong] -or
            $Value -is [short] -or $Value -is [ushort] -or
            $Value -is [byte] -or $Value -is [sbyte] -or $Value -is [bigint]
        return ($isInteger -and $Value -ge $Minimum)
    }

    $errors = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $engine = Get-ConfigField $Config 'engine'
    if ($engine -isnot [string] -or $engine -notin @('anime4kcpp', 'ncnn', 'realcugan', 'magpie', 'comfyui')) {
        $errors.Add('engine must be one of anime4kcpp, ncnn, realcugan, magpie, or comfyui.')
    }

    $suffix = Get-ConfigField $Config 'output_suffix'
    if ($suffix -isnot [string] -or [string]::IsNullOrWhiteSpace($suffix) -or $suffix -match '[\\/:*?"<>|]') {
        $errors.Add('output_suffix must be a non-empty string without invalid path characters.')
    }

    $absent = [object]::new()
    $pathFields = [ordered]@{
        ncnn = @('backend_path', 'model_dir')
        anime4kcpp = @('backend_path')
        magpie = @('exe_path')
    }
    foreach ($sectionName in $pathFields.Keys) {
        $section = Get-ConfigField $Config $sectionName $absent
        if ([object]::ReferenceEquals($section, $absent)) { continue }

        switch ($sectionName) {
            'ncnn' {
                $scale = Get-ConfigField $section 'scale'
                if (($scale -isnot [string] -and -not (Test-ConfigInteger $scale 0)) -or
                    [string]$scale -notin @('auto', '2', '3', '4')) {
                    $errors.Add('ncnn.scale must be auto, 2, 3, or 4.')
                }
                if (-not (Test-ConfigInteger (Get-ConfigField $section 'tile') 0)) {
                    $errors.Add('ncnn.tile must be an integer greater than or equal to 0.')
                }
                $threads = Get-ConfigField $section 'threads'
                if ($threads -isnot [string] -or $threads -notmatch '^\d+:\d+:\d+$') {
                    $errors.Add('ncnn.threads must be three integers separated by colons.')
                }
                $format = Get-ConfigField $section 'format'
                if ($format -isnot [string] -or $format -notin @('png', 'jpg', 'webp')) {
                    $errors.Add('ncnn.format must be png, jpg, or webp.')
                }
                foreach ($fieldName in $pathFields['ncnn']) {
                    $value = Get-ConfigField $section $fieldName
                    if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
                        $errors.Add("ncnn.$fieldName must be a non-empty string.")
                    }
                }
            }
            'anime4kcpp' {
                $processor = Get-ConfigField $section 'processor'
                if ($processor -isnot [string] -or $processor -notin @('auto', 'cpu', 'opencl', 'cuda')) {
                    $errors.Add('anime4kcpp.processor must be auto, cpu, opencl, or cuda.')
                }
                if (-not (Test-ConfigInteger (Get-ConfigField $section 'device') 0)) {
                    $errors.Add('anime4kcpp.device must be an integer greater than or equal to 0.')
                }
                $existingOutput = Get-ConfigField $section 'existing_output'
                if ($existingOutput -isnot [string] -or $existingOutput -notin @('rename', 'overwrite', 'skip')) {
                    $errors.Add('anime4kcpp.existing_output must be rename, overwrite, or skip.')
                }
                if (-not (Test-ConfigInteger (Get-ConfigField $section 'batch_size') 1)) {
                    $errors.Add('anime4kcpp.batch_size must be an integer greater than or equal to 1.')
                }
                $backendPath = Get-ConfigField $section 'backend_path'
                if ($backendPath -isnot [string] -or [string]::IsNullOrWhiteSpace($backendPath)) {
                    $errors.Add('anime4kcpp.backend_path must be a non-empty string.')
                }
            }
            'magpie' {
                foreach ($fieldName in 'startup_wait_ms', 'scale_wait_ms', 'screenshot_wait_ms') {
                    if (-not (Test-ConfigInteger (Get-ConfigField $section $fieldName) 100)) {
                        $errors.Add("magpie.$fieldName must be an integer greater than or equal to 100.")
                    }
                }
            }
        }

        if (-not $CheckFiles -or [string]::IsNullOrWhiteSpace($BaseDir)) { continue }
        foreach ($fieldName in $pathFields[$sectionName]) {
            $path = Get-ConfigField $section $fieldName $absent
            if ([object]::ReferenceEquals($path, $absent)) { continue }

            $exists = $false
            if ($path -is [string] -and -not [string]::IsNullOrWhiteSpace($path)) {
                try {
                    $resolvedPath = $path
                    if (-not [IO.Path]::IsPathRooted($path)) {
                        $resolvedPath = Join-Path -Path $BaseDir -ChildPath $path -ErrorAction Stop
                    }
                    $exists = Test-Path -LiteralPath $resolvedPath -ErrorAction Stop
                } catch {
                    $exists = $false
                }
            }
            if (-not $exists) {
                $message = "$sectionName.$fieldName path does not exist: '$path'."
                if ($sectionName -eq $engine) {
                    $errors.Add($message)
                } else {
                    $warnings.Add($message)
                }
            }
        }
    }

    return [pscustomobject]@{
        Ok = ($errors.Count -eq 0)
        Engine = [string]$engine
        Errors = $errors.ToArray()
        Warnings = $warnings.ToArray()
    }
}

function Test-IUKConfigFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$CheckFiles
    )

    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction Stop)) {
            throw "Config file not found: $Path"
        }
        $Path = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath
        $cfg = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop |
            ConvertFrom-Json -NoEnumerate -ErrorAction Stop
        if ($cfg -isnot [pscustomobject]) { throw 'Expected a JSON object.' }
    } catch {
        return [pscustomobject]@{
            Ok = $false
            Engine = ''
            Errors = @("Could not load config file '$Path': $($_.Exception.Message)")
            Warnings = @()
        }
    }

    return Test-IUKConfigObject -Config $cfg -BaseDir (Split-Path -Parent ([IO.Path]::GetFullPath($Path))) -CheckFiles:$CheckFiles
}
