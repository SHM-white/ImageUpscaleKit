param(
    [string]$MdOut,
    [string]$CsvOut = '',
    [string]$JsonOut = '',
    [switch]$Json
)

function Get-IUKModelRegistry {
    param(
        [string]$Root = $PSScriptRoot,
        [string]$Family
    )
    $regPath = Join-Path $Root 'models\registry.json'
    if (-not (Test-Path -LiteralPath $regPath -PathType Leaf)) {
        throw "Model registry not found: $regPath"
    }
    $reg = Get-Content -LiteralPath $regPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if (-not $reg.models) { throw "Model registry has no entries: $regPath" }
    $items = @($reg.models)
    if ($Family) {
        $items = @($items | Where-Object { [string]$_.family -ieq $Family })
    }
    return $items
}

function Resolve-IUKComfyModelSubdir {
    param(
        [string]$ComfyInstallDir,
        [Parameter(Mandatory = $true)] [string]$Subfolder
    )
    if ([string]::IsNullOrWhiteSpace($ComfyInstallDir) -or -not (Test-Path -LiteralPath $ComfyInstallDir -PathType Container)) {
        return ''
    }
    $ComfyInstallDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ComfyInstallDir)
    $nested = Join-Path $ComfyInstallDir ("ComfyUI\models\$Subfolder")
    if (Test-Path -LiteralPath (Join-Path $ComfyInstallDir 'ComfyUI') -PathType Container) {
        return $nested
    }
    return (Join-Path $ComfyInstallDir ("models\$Subfolder"))
}

function Resolve-IUKModelTargetPath {
    param(
        [Parameter(Mandatory = $true)] $Entry,
        [string]$Root = $PSScriptRoot,
        [string]$ComfyInstallDir = '',
        [string]$TargetDirOverride = ''
    )
    $fileName = [string]($Entry.check_relative_path ?? $Entry.filename)
    if (-not $fileName -or [IO.Path]::IsPathRooted($fileName) -or $fileName.Contains(':') -or
        ($fileName -split '[/\\]') -contains '..' -or -not [IO.Path]::GetFileName($fileName)) {
        throw "Invalid registry target path for '$($Entry.id)': $fileName"
    }
    if ($TargetDirOverride) {
        return (Join-Path $TargetDirOverride ([IO.Path]::GetFileName($fileName)))
    }
    switch ([string]$Entry.target_dir_type) {
        'ncnn_models' { return (Join-Path (Join-Path $Root 'models') $fileName) }
        'realcugan_bin' { return (Join-Path (Join-Path $Root 'bin\realcugan') $fileName) }
        'anime4kcpp_bin' { return (Join-Path (Join-Path $Root 'bin\anime4kcpp') $fileName) }
        'comfy_upscale_models' {
            $dir = Resolve-IUKComfyModelSubdir -ComfyInstallDir $ComfyInstallDir -Subfolder 'upscale_models'
            if ($dir) { return (Join-Path $dir ([IO.Path]::GetFileName($fileName))) }
            return ''
        }
        'comfy_checkpoints' {
            $dir = Resolve-IUKComfyModelSubdir -ComfyInstallDir $ComfyInstallDir -Subfolder 'checkpoints'
            if ($dir) { return (Join-Path $dir ([IO.Path]::GetFileName($fileName))) }
            return ''
        }
        default { return (Join-Path (Join-Path $Root 'models') $fileName) }
    }
}

function Get-IUKModelStatus {
    param(
        [string]$Root = $PSScriptRoot,
        [string]$ComfyInstallDir = '',
        [string]$Family = '',
        [switch]$InstalledOnly
    )
    if (-not $ComfyInstallDir -and (Test-Path -LiteralPath (Join-Path $Root 'ConfigHelpers.ps1') -PathType Leaf)) {
        try {
            . (Join-Path $Root 'ConfigHelpers.ps1')
            $allCfg = Get-IUKConfig -Root $Root
            if ($allCfg.LocalReadError) { Write-Warning "Could not read local config: $($allCfg.LocalPath)" }
            $inst = Get-IUKActiveComfyInstance -LocalCfg $allCfg.Local
            if ($inst -and $inst.install_dir) { $ComfyInstallDir = [string]$inst.install_dir }
        } catch { Write-Warning "Could not resolve the configured ComfyUI directory: $_" }
    }

    $entries = @(Get-IUKModelRegistry -Root $Root -Family $Family)
    $list = [System.Collections.Generic.List[object]]::new()

    foreach ($e in $entries) {
        $resolved = Resolve-IUKModelTargetPath -Entry $e -Root $Root -ComfyInstallDir $ComfyInstallDir
        $installed = $false
        $sizeBytes = 0L
        if ($resolved -and (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            $sizeBytes = (Get-Item -LiteralPath $resolved -ErrorAction Stop).Length
            $installed = $sizeBytes -gt 0
            if ($installed -and $e.id -eq 'realesrgan-x4plus-anime') {
                $installed = Test-Path -LiteralPath ([IO.Path]::ChangeExtension($resolved, '.param')) -PathType Leaf
            }
        }
        if ($InstalledOnly -and -not $installed) { continue }

        $statusLabel = if ($installed) { '已安装' }
                       elseif ($e.manual_download_required) { '需手动下载' }
                       else { '未安装' }

        [void]$list.Add([pscustomobject]@{
            Id = [string]$e.id
            Name = [string]$e.name
            Family = [string]$e.family
            Engine = [string]$e.engine
            Scale = $e.scale
            Filename = [string]$e.filename
            Version = [string]$e.version
            License = [string]$e.license
            CommercialUse = [bool]$e.commercial_use
            DownloadUrl = [string]$e.download_url
            Sha256 = [string]($e.sha256 ?? '')
            Installed = $installed
            StatusLabel = $statusLabel
            ResolvedPath = $resolved
            SizeBytes = $sizeBytes
            Notes = [string]($e.notes ?? '')
        })
    }
    return $list.ToArray()
}

if ($MdOut) {
    try {
        $lines = @(
            '| 模型 ID | 名称 | 引擎 | 状态 |'
            '| --- | --- | --- | --- |'
            foreach ($model in (Get-IUKModelStatus)) {
                $cells = foreach ($value in $model.Id, $model.Name, $model.Engine, $model.StatusLabel) {
                    ([string]$value).Replace('\', '\\').Replace('|', '\|') -replace '[\r\n]+', ' '
                }
                '| {0} |' -f ($cells -join ' | ')
            }
        )
        $reportPath = [IO.Path]::GetFullPath($MdOut, (Get-Location -PSProvider FileSystem).ProviderPath)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($reportPath))
        [IO.File]::WriteAllLines($reportPath, $lines, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Warning "Could not write model status Markdown: $($_.Exception.Message)" -WarningAction Continue
    }
}

if ($CsvOut) {
    try {
        $csvPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsvOut)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($csvPath))
        Get-IUKModelStatus | ForEach-Object {
            $row = [ordered]@{}
            foreach ($property in $_.PSObject.Properties) {
                $value = $property.Value
                if ($null -ne $value -and $value -isnot [string] -and $value -isnot [ValueType]) {
                    $value = ConvertTo-Json -InputObject $value -Depth 4 -Compress
                }
                $row[$property.Name] = $value
            }
            [pscustomobject]$row
        } | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

if ($Json -or $JsonOut) {
    $statusJson = ConvertTo-Json -InputObject @(Get-IUKModelStatus) -Depth 5
    if ($Json) {
        $statusJson
    }
    if ($JsonOut) {
        try {
            $jsonPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
            $parent = [IO.Path]::GetDirectoryName($jsonPath)
            if ($parent) {
                [void][IO.Directory]::CreateDirectory($parent)
            }
            [IO.File]::WriteAllText($jsonPath, $statusJson, [System.Text.UTF8Encoding]::new($false))
        } catch {
            Write-Error -ErrorRecord $_ -ErrorAction Continue
        }
    }
}

function Install-IUKModel {
    param(
        [Parameter(Mandatory = $true)] [string]$ModelId,
        [string]$Root = $PSScriptRoot,
        [string]$ComfyInstallDir = '',
        [string]$TargetDir = '',
        [switch]$Force
    )
    $ErrorActionPreference = 'Stop'
    . (Join-Path $PSScriptRoot 'ConfigHelpers.ps1')
    $Root = Resolve-IUKFilePath $Root
    $entries = @(Get-IUKModelRegistry -Root $Root)
    $entry = @($entries | Where-Object { $_.id -eq $ModelId }) | Select-Object -First 1
    if (-not $entry) { throw "Model ID not found in registry: $ModelId" }

    if ($entry.manual_download_required) {
        throw "Model '$ModelId' requires manual download due to size/license ($($entry.license)): $($entry.download_url)"
    }
    if (-not $entry.download_url) {
        throw "No download URL configured for model '$ModelId'."
    }

    if ($entry.id -in 'realcugan-ncnn-vulkan-pack','realesrgan-x4plus-anime') {
        $engine = if ($entry.id -eq 'realcugan-ncnn-vulkan-pack') { 'realcugan' } else { 'ncnn' }
        $setupLog = New-IUKRunLog $Root 'model-manager'
        try {
            Write-IUKRunLog $setupLog 'model-manager' "Installing bundled model '$ModelId' via Setup ($engine)."
            $setupScript = if ($engine -eq 'ncnn') { 'Setup-RealESRGAN.ps1' } else { 'Setup-RealCUGAN.ps1' }
            & (Join-Path $Root $setupScript) | Out-Null
            $result = Resolve-IUKModelTargetPath -Entry $entry -Root $Root
            if (-not [IO.File]::Exists($result) -or [IO.FileInfo]::new($result).Length -eq 0) {
                throw "Setup completed without installing '$result'."
            }
            if ($engine -eq 'ncnn' -and -not [IO.File]::Exists([IO.Path]::ChangeExtension($result, '.param'))) {
                throw "Setup completed without installing the model parameter file for '$result'."
            }
            Write-IUKRunLog $setupLog 'model-manager' "Installed: $result"
            return $result
        } catch {
            Write-IUKFailureLog $setupLog 'model-manager' $_.Exception.Message
            throw "Setup failed for '$ModelId'. Log: $setupLog`n$($_.Exception.Message)"
        }
    }

    if (-not $ComfyInstallDir -and -not $TargetDir -and (Test-Path -LiteralPath (Join-Path $Root 'ConfigHelpers.ps1') -PathType Leaf)) {
        $allCfg = Get-IUKConfig -Root $Root
        if ($allCfg.LocalReadError) { throw "Could not read local config: $($allCfg.LocalPath). Provide -ComfyInstallDir or -TargetDir." }
        $inst = Get-IUKActiveComfyInstance -LocalCfg $allCfg.Local
        if ($inst -and $inst.install_dir) { $ComfyInstallDir = [string]$inst.install_dir }
    }

    $dest = Resolve-IUKModelTargetPath -Entry $entry -Root $Root -ComfyInstallDir $ComfyInstallDir -TargetDirOverride $TargetDir
    if (-not $dest) {
        throw "Target directory could not be resolved for '$ModelId'. Provide -TargetDir or -ComfyInstallDir."
    }

    $dest = Resolve-IUKFilePath $dest
    $parent = [IO.Path]::GetDirectoryName($dest)
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $key = [Convert]::ToHexString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($dest.ToUpperInvariant()))) }
    finally { $hash.Dispose() }
    # The lock is released by the OS if the GUI forcibly ends its installer process.
    $tmp = Join-Path $parent ".iuk-model-$key.part"
    $log = New-IUKRunLog $Root 'model-manager'
    $mutex = [Threading.Mutex]::new($false, "Global\ImageUpscaleKit.Model.$key")
    $ownsLock = $false
    try {
        try { $ownsLock = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $ownsLock = $true }
        if (-not $ownsLock) { throw "Another model install is writing to: $dest" }
        if ([IO.Directory]::Exists($dest)) { throw "Model target is a directory: $dest" }
        [void][IO.Directory]::CreateDirectory($parent)
        [IO.File]::Delete($tmp)
        if ([IO.File]::Exists($dest) -and -not $Force -and [IO.FileInfo]::new($dest).Length -gt 0) {
            if (-not $entry.sha256) {
                Write-Host "Model already present (no pinned SHA-256): $dest"
                return $dest
            }
            if ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -ieq [string]$entry.sha256) {
                Write-Host "Model already installed and verified: $dest"
                return $dest
            }
        }

        $http = [Net.Http.HttpClient]::new()
        $http.Timeout = [Threading.Timeout]::InfiniteTimeSpan
        $timeout = [Threading.CancellationTokenSource]::new([TimeSpan]::FromMinutes(30))
        try {
            $http.DefaultRequestHeaders.UserAgent.ParseAdd('ImageUpscaleKit/1.0')
            $message = "Downloading $($entry.name) from $($entry.download_url) to $dest"
            Write-IUKRunLog $log 'model-manager' $message
            Write-Host $message
            $response = $http.GetAsync([string]$entry.download_url, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $timeout.Token).GetAwaiter().GetResult()
            try {
                if (-not $response.IsSuccessStatusCode) {
                    throw "Download failed (HTTP $([int]$response.StatusCode) $($response.ReasonPhrase)): $($entry.download_url)"
                }
                $totalBytes = $response.Content.Headers.ContentLength
                $readTotal = 0L
                $inStream = $response.Content.ReadAsStreamAsync($timeout.Token).GetAwaiter().GetResult()
                try {
                    $outStream = [IO.File]::Open($tmp, [IO.FileMode]::CreateNew)
                    try {
                        $buffer = [byte[]]::new(65536)
                        $lastPct = 0
                        $nextUnknownMb = 5L
                        while (($count = $inStream.ReadAsync($buffer, 0, $buffer.Length, $timeout.Token).GetAwaiter().GetResult()) -gt 0) {
                            $outStream.Write($buffer, 0, $count)
                            $readTotal += $count
                            if ($totalBytes -gt 0) {
                                $pct = [Math]::Min(99, [Math]::Floor($readTotal * 100.0 / $totalBytes))
                                if ($pct -ge ($lastPct + 10)) {
                                    $lastPct = $pct
                                    Write-Host ("Progress: {0}% ({1:F1} / {2:F1} MB)" -f $pct, ($readTotal / 1MB), ($totalBytes / 1MB))
                                }
                            } elseif (($readTotal / 1MB) -ge $nextUnknownMb) {
                                Write-Host ("Progress: {0:F1} MB downloaded" -f ($readTotal / 1MB))
                                $nextUnknownMb += 5L
                            }
                        }
                    } finally { $outStream.Dispose() }
                } finally { $inStream.Dispose() }
                if ($readTotal -eq 0) { throw 'Downloaded file is empty.' }
                if ($null -ne $totalBytes -and $readTotal -ne $totalBytes) {
                    throw "Incomplete download for '$ModelId' (expected $totalBytes bytes, received $readTotal)."
                }
            } finally { $response.Dispose() }
        } finally {
            $timeout.Dispose()
            $http.Dispose()
        }

        $actualHash = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash
        if ($entry.sha256 -and $actualHash -ine [string]$entry.sha256) {
            throw "SHA-256 mismatch for '$ModelId'. Expected: $($entry.sha256), Actual: $actualHash"
        }
        [IO.File]::Move($tmp, $dest, $true)
        $verification = if ($entry.sha256) { 'pinned SHA-256 verified' } else { 'no pinned SHA-256' }
        $message = "Installed model: $dest ($verification; SHA-256: $actualHash)"
        Write-IUKRunLog $log 'model-manager' $message
        Write-Host $message -ForegroundColor Green
        return $dest
    } catch {
        Write-IUKFailureLog $log 'model-manager' $_.Exception.Message
        throw "Model install failed for '$ModelId'. Log: $log`n$($_.Exception.Message)"
    } finally {
        try {
            if ($ownsLock) {
                try { [IO.File]::Delete($tmp) }
                catch { Write-Warning "Could not remove model staging file '$tmp': $_" }
                $mutex.ReleaseMutex()
            }
        } finally { $mutex.Dispose() }
    }
}
