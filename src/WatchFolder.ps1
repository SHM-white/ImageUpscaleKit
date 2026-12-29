function Get-IUKWatchFingerprint {
    param([System.IO.FileInfo]$File, [string]$WatchDir)

    $watchPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($WatchDir)
    $relativePath = [System.IO.Path]::GetRelativePath($watchPath, $File.FullName)
    [pscustomobject]@{
        Key = $relativePath.Replace('\', '/').ToLowerInvariant()
        Fingerprint = '{0}|{1}' -f $File.Length, $File.LastWriteTimeUtc.Ticks
    }
}

function Test-IUKFileStable {
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$StabilityWaitMs = 250
    )

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    try {
        $file = [System.IO.FileInfo]::new($fullPath)
        $length = $file.Length
        $writeTicks = $file.LastWriteTimeUtc.Ticks
        if ($StabilityWaitMs -gt 0) {
            Start-Sleep -Milliseconds $StabilityWaitMs
            $file.Refresh()
            if ($file.Length -ne $length -or $file.LastWriteTimeUtc.Ticks -ne $writeTicks) {
                return $false
            }
        }

        $stream = [System.IO.File]::Open($fullPath, 'Open', 'Read', [System.IO.FileShare]::None)
        $stream.Dispose()
        return $true
    } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
        return $false
    }
}

function Resolve-IUKWatchOutputPath {
    param(
        [Parameter(Mandatory)][string]$OutputDir,
        [Parameter(Mandatory)][string]$SourcePath,
        [int]$Scale = 2,
        [string]$Extension = '.png'
    )

    if (-not $Extension.StartsWith('.')) {
        $Extension = '.' + $Extension
    }
    $outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($SourcePath)
    $baseName = '{0}_x{1}' -f $stem, $Scale
    $candidate = Join-Path $outputPath ($baseName + $Extension)
    $suffix = 1
    while (Test-Path -LiteralPath $candidate) {
        $candidate = Join-Path $outputPath ('{0}_{1}{2}' -f $baseName, $suffix, $Extension)
        $suffix++
    }
    return $candidate
}

function Get-IUKWatchCandidateFiles {
    param(
        [Parameter(Mandatory)][string]$WatchDir,
        [hashtable]$ProcessedMap = @{},
        [switch]$Recurse
    )

    $extensions = '.png', '.jpg', '.jpeg', '.webp', '.bmp'
    Get-ChildItem -LiteralPath $WatchDir -File -Force -Recurse:$Recurse -ErrorAction Stop |
        Where-Object {
            $file = $_
            if (($file.Attributes -band [System.IO.FileAttributes]::Hidden) -or
                $file.Name -like '~*' -or $file.Name -eq '.watch-state.json' -or
                $file.Extension -notin $extensions) {
                return $false
            }
            if ($ProcessedMap.Count -eq 0) {
                return $true
            }

            $identity = Get-IUKWatchFingerprint -File $file -WatchDir $WatchDir
            return -not ($ProcessedMap.ContainsKey($identity.Key) -and
                $ProcessedMap[$identity.Key].fingerprint -eq $identity.Fingerprint)
        } |
        Sort-Object -Property FullName -CaseSensitive
}

function Invoke-IUKWatchPass {
    param(
        [Parameter(Mandatory)][string]$WatchDir,
        [Parameter(Mandatory)][string]$OutputDir,
        [string]$StatePath = (Join-Path $WatchDir '.watch-state.json'),
        [ValidateSet(2, 4)][int]$Scale = 2,
        [int]$StabilityWaitMs = 250,
        [string]$Preset = '',
        [switch]$Recurse,
        [switch]$DryRun,
        [scriptblock]$Processor
    )

    $ErrorActionPreference = 'Stop'
    $watchPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($WatchDir)
    $outputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
    $stateFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StatePath)
    if (-not $DryRun) {
        [void][System.IO.Directory]::CreateDirectory($outputDirectory)
    }

    $processedMap = @{}
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
        try {
            $stateJson = Get-Content -LiteralPath $stateFile -Raw -Encoding utf8
            $savedMap = ConvertFrom-Json -InputObject $stateJson -AsHashtable -NoEnumerate
            if ($savedMap -isnot [System.Collections.IDictionary]) {
                throw 'Expected a JSON object keyed by relative source path.'
            }
            foreach ($key in $savedMap.Keys) {
                $entry = $savedMap[$key]
                if ($entry -is [System.Collections.IDictionary] -and $entry['fingerprint'] -is [string]) {
                    $processedMap[$key] = $entry
                }
            }
        } catch {
            Write-Warning "Could not load watch state '$stateFile': $($_.Exception.Message)"
        }
    }

    if ($null -eq $Processor) {
        $upscalePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Upscale.ps1'
        $Processor = {
            param($sourcePath, $outputPath, $scale)

            $upscaleArgs = @('-NoProfile', '-NonInteractive', '-File', $upscalePath, '-InputPath', $sourcePath, '-OutputPath', $outputPath, '-Scale', $scale)
            if ($Preset -ne '') { $upscaleArgs += @('-Preset', $Preset) }
            & pwsh @upscaleArgs
            if ($LASTEXITCODE -ne 0) {
                throw "Upscale.ps1 exited with code $LASTEXITCODE."
            }
        }
    }

    $processed = [System.Collections.Generic.List[object]]::new()
    $skipped = [System.Collections.Generic.List[object]]::new()
    $failed = [System.Collections.Generic.List[object]]::new()
    # Include unchanged images in the pass summary without waiting on them.
    $files = Get-IUKWatchCandidateFiles -WatchDir $watchPath -Recurse:$Recurse
    foreach ($file in $files) {
        $sourcePath = $file.FullName
        try {
            $identity = Get-IUKWatchFingerprint -File $file -WatchDir $watchPath
            if ($processedMap.ContainsKey($identity.Key) -and
                $processedMap[$identity.Key].fingerprint -eq $identity.Fingerprint) {
                $skipped.Add([pscustomobject]@{ source = $sourcePath; reason = 'unchanged' })
                continue
            }
            if (-not (Test-IUKFileStable -Path $sourcePath -StabilityWaitMs $StabilityWaitMs)) {
                $skipped.Add([pscustomobject]@{ source = $sourcePath; reason = 'unstable' })
                continue
            }

            $outPath = Resolve-IUKWatchOutputPath -OutputDir $outputDirectory -SourcePath $sourcePath -Scale $Scale
            if (-not $DryRun) {
                $file.Refresh()
                $identity = Get-IUKWatchFingerprint -File $file -WatchDir $watchPath
                $null = & $Processor $sourcePath $outPath $Scale
                $processedMap[$identity.Key] = @{
                    fingerprint = $identity.Fingerprint
                    output_path = $outPath
                    processed_at = [DateTime]::UtcNow.ToString('o')
                }
            }
            $processed.Add([pscustomobject]@{ source = $sourcePath; output_path = $outPath })
        } catch {
            $message = $_.Exception.Message
            $failed.Add([pscustomobject]@{ source = $sourcePath; error = $message })
            Write-Warning "Could not process '$sourcePath': $message"
        }
    }

    if (-not $DryRun -and $processed.Count -gt 0) {
        $stateDirectory = [System.IO.Path]::GetDirectoryName($stateFile)
        [void][System.IO.Directory]::CreateDirectory($stateDirectory)
        $tmp = Join-Path $stateDirectory ('.watch-state-' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            $json = ConvertTo-Json -InputObject $processedMap -Depth 10
            Set-Content -LiteralPath $tmp -Value $json -Encoding utf8
            Move-Item -LiteralPath $tmp -Destination $stateFile -Force
        } finally {
            if (Test-Path -LiteralPath $tmp) {
                Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
            }
        }
    }

    [pscustomobject]@{
        Processed = $processed.ToArray()
        Skipped = $skipped.ToArray()
        Failed = $failed.ToArray()
        DryRun = [bool]$DryRun
        StatePath = $StatePath
    }
}

function Start-IUKWatchFolder {
    param(
        [Parameter(Mandatory)][string]$WatchDir,
        [Parameter(Mandatory)][string]$OutputDir,
        [int]$Scale = 2,
        [int]$IntervalSeconds = 3,
        [int]$StabilityWaitMs = 250,
        [switch]$Once,
        [int]$MaxPasses = 0,
        [scriptblock]$Processor
    )

    $passParams = @{
        WatchDir = $WatchDir
        OutputDir = $OutputDir
        Scale = $Scale
        StabilityWaitMs = $StabilityWaitMs
        Processor = $Processor
    }
    $passes = [System.Collections.Generic.List[object]]::new()
    do {
        $passes.Add((Invoke-IUKWatchPass @passParams))
        if ($Once -or ($MaxPasses -gt 0 -and $passes.Count -ge $MaxPasses)) {
            break
        }
        Start-Sleep -Seconds $IntervalSeconds
    } while ($true)

    return $passes.ToArray()
}
