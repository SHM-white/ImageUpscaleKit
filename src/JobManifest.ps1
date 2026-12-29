if (-not (Get-Command -Name Get-IUKImageDimensions -CommandType Function -ErrorAction SilentlyContinue) -or
    -not (Get-Command -Name Get-IUKUpscalePlan -CommandType Function -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'TilePlanner.ps1')
}
if (-not (Get-Command -Name Test-IUKConfigObject -CommandType Function -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'ConfigValidator.ps1')
}

function Test-IUKJobManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()][AllowEmptyString()][object]$Manifest,
        [string]$BaseDir = '.'
    )

    function Get-ManifestField($Object, [string]$Name, $DefaultValue) {
        if ($Object -is [System.Collections.IDictionary]) {
            if ($Object.Contains($Name)) { return ,$Object[$Name] }
        } elseif ($Object -is [pscustomobject]) {
            $property = $Object.PSObject.Properties[$Name]
            if ($null -ne $property) { return ,$property.Value }
        }
        return ,$DefaultValue
    }

    function Test-ManifestInteger($Value) {
        return ($Value -is [int] -or $Value -is [long] -or $Value -is [uint] -or
            $Value -is [ulong] -or $Value -is [short] -or $Value -is [ushort] -or
            $Value -is [byte] -or $Value -is [sbyte] -or $Value -is [bigint])
    }

    $errors = [System.Collections.Generic.List[string]]::new()
    $jobs = [System.Collections.Generic.List[object]]::new()
    $manifestJobs = @()
    if ($Manifest -is [pscustomobject] -or $Manifest -is [System.Collections.IDictionary]) {
        $version = Get-ManifestField $Manifest 'version'
        if (-not (Test-ManifestInteger $version) -or $version -ne 1) {
            $errors.Add('version must be the integer 1.')
        }

        $jobArray = Get-ManifestField $Manifest 'jobs'
        if ($jobArray -isnot [array] -or $jobArray.Rank -ne 1 -or $jobArray.Length -eq 0) {
            $errors.Add('jobs must be a non-empty array.')
        } else {
            $manifestJobs = $jobArray
        }
    } else {
        $errors.Add('The job manifest must be an object with version and jobs fields.')
    }

    $basePath = $null
    if ($manifestJobs.Count -gt 0) {
        try {
            $basePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BaseDir)
            if (-not [IO.Path]::IsPathFullyQualified($basePath)) {
                throw 'The base directory must resolve to a fully qualified filesystem path.'
            }
        } catch {
            $errors.Add("Invalid base directory '$BaseDir': $($_.Exception.Message)")
            $basePath = $null
        }
    }

    $pathComparer = if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $outputPaths = [System.Collections.Generic.Dictionary[string, string]]::new($pathComparer)
    $ids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($index = 0; $index -lt $manifestJobs.Count; $index++) {
        $job = $manifestJobs[$index]
        $label = "jobs[$index]"
        if ($job -isnot [pscustomobject] -and $job -isnot [System.Collections.IDictionary]) {
            $errors.Add("$label must be an object.")
            continue
        }

        $previousErrorCount = $errors.Count
        $id = Get-ManifestField $job 'id'
        if ($id -isnot [string] -or [string]::IsNullOrWhiteSpace($id)) {
            $errors.Add("$label id must be a non-empty string.")
        } else {
            $label = "$label ('$id')"
            if (-not $ids.Add($id)) {
                $errors.Add("$label has a duplicate job ID.")
            }
        }

        $paths = @{}
        foreach ($fieldName in 'input', 'output_dir') {
            $path = Get-ManifestField $job $fieldName
            if ($path -isnot [string] -or [string]::IsNullOrWhiteSpace($path)) {
                $errors.Add("$label $fieldName must be a non-empty string.")
            } elseif ($null -ne $basePath) {
                try {
                    $paths[$fieldName] = [IO.Path]::GetFullPath($path, $basePath)
                } catch {
                    $errors.Add("$label $fieldName path is invalid: $($_.Exception.Message)")
                }
            }
        }

        if ($paths.ContainsKey('output_dir')) {
            $outputDir = [IO.Path]::TrimEndingDirectorySeparator($paths['output_dir'])
            if (-not $outputPaths.TryAdd($outputDir, $label)) {
                $errors.Add("$label has an output path collision with $($outputPaths[$outputDir]): '$outputDir'.")
            }
        }

        $engine = Get-ManifestField $job 'engine' 'ncnn'
        if ($engine -isnot [string] -or $engine -notin @('ncnn', 'anime4kcpp', 'realcugan', 'comfyui')) {
            $errors.Add("$label engine must be ncnn, anime4kcpp, realcugan, or comfyui.")
        }

        $scale = Get-ManifestField $job 'scale'
        if (-not (Test-ManifestInteger $scale) -or $scale -notin 2, 3, 4) {
            $errors.Add("$label scale must be 2, 3, or 4.")
        }

        $vramGb = Get-ManifestField $job 'vram_gb'
        $isNumeric = (Test-ManifestInteger $vramGb) -or $vramGb -is [double] -or
            $vramGb -is [single] -or $vramGb -is [decimal]
        if (-not $isNumeric -or -not [double]::IsFinite([double]$vramGb) -or
            $vramGb -le 0 -or $vramGb -gt ([double]::MaxValue / 1024)) {
            $errors.Add("$label vram_gb must be a positive finite number within the planner's range.")
        }

        $precision = Get-ManifestField $job 'precision'
        if ($precision -isnot [string] -or $precision -notin @('fp16', 'fp32')) {
            $errors.Add("$label precision must be fp16 or fp32.")
        }

        if ($errors.Count -eq $previousErrorCount -and $null -ne $basePath) {
            $jobs.Add([pscustomobject]@{
                Id = $id
                InputPath = $paths['input']
                OutputDir = $outputDir
                Engine = $engine.ToLowerInvariant()
                Scale = [int]$scale
                VramGb = [double]$vramGb
                Precision = $precision.ToLowerInvariant()
            })
        }
    }

    return [pscustomobject]@{
        Ok = ($errors.Count -eq 0)
        Errors = $errors.ToArray()
        Warnings = @()
        Jobs = $jobs.ToArray()
    }
}

function Invoke-IUKJobManifestPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [switch]$DryRun,
        [string]$WriteChecksumPath
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    $results = [System.Collections.Generic.List[object]]::new()
    $jobs = @()
    $baseDir = $null
    try {
        $path = (Resolve-Path -LiteralPath $ManifestPath -ErrorAction Stop).ProviderPath
        $baseDir = [IO.Path]::GetDirectoryName($path)
        $manifest = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop |
            ConvertFrom-Json -NoEnumerate -ErrorAction Stop
        $validation = Test-IUKJobManifest -Manifest $manifest -BaseDir $baseDir
        if ($validation.Ok) {
            $jobs = $validation.Jobs
        } else {
            $errors.AddRange($validation.Errors)
        }
    } catch {
        $errors.Add("Could not load job manifest '$ManifestPath': $($_.Exception.Message)")
    }

    $plannedCount = 0
    foreach ($job in $jobs) {
        $result = [pscustomobject]@{
            Id = $job.Id
            InputPath = $job.InputPath
            OutputDir = $job.OutputDir
            Ok = $false
            Dimensions = $null
            Plan = $null
            Sha256 = $null
            Error = $null
        }

        try {
            if (-not (Test-Path -LiteralPath $job.InputPath -PathType Leaf -ErrorAction Stop)) {
                throw "Input file not found: '$($job.InputPath)'."
            }
            $result.Sha256 = (Get-FileHash -LiteralPath $job.InputPath -Algorithm SHA256 -ErrorAction Stop).Hash
            $result.Dimensions = Get-IUKImageDimensions -Path $job.InputPath
            $planParameters = @{
                Width = $result.Dimensions.Width
                Height = $result.Dimensions.Height
                Engine = $job.Engine
                Scale = $job.Scale
                VramGb = $job.VramGb
                Precision = $job.Precision
            }
            $result.Plan = Get-IUKUpscalePlan @planParameters
            $result.Ok = $true
            $plannedCount++
        } catch {
            $result.Error = $_.Exception.Message
            $errors.Add("Job '$($job.Id)': $($result.Error)")
        }

        $results.Add($result)
    }

    if ($jobs.Count -gt 0 -and $PSBoundParameters.ContainsKey('WriteChecksumPath')) {
        try {
            $checksumPath = [IO.Path]::GetFullPath($WriteChecksumPath, $baseDir)
            $checksumManifest = [pscustomobject]@{
                Version = 1
                Algorithm = 'SHA256'
                Files = @(foreach ($result in $results) {
                    if ($null -ne $result.Sha256) {
                        [pscustomobject]@{
                            Id = $result.Id
                            Path = $result.InputPath
                            Sha256 = $result.Sha256
                        }
                    }
                })
            }
            $checksumManifest | ConvertTo-Json -Depth 4 -ErrorAction Stop |
                Set-Content -LiteralPath $checksumPath -Encoding UTF8 -ErrorAction Stop
        } catch {
            $errors.Add("Could not write checksum manifest '$WriteChecksumPath': $($_.Exception.Message)")
        }
    }

    return [pscustomobject]@{
        Ok = ($errors.Count -eq 0)
        JobCount = $jobs.Count
        PlannedCount = $plannedCount
        FailedCount = $results.Count - $plannedCount
        DryRun = [bool]$DryRun
        Results = $results.ToArray()
        Errors = $errors.ToArray()
    }
}
