function Resolve-IUKSetupRelease([string]$Engine, [string]$LocalArchive) {
    $versions = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'versions.json') -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
    $entry = $versions[$Engine]
    if (-not $entry) { throw "Missing versions.json entry for $Engine." }
    $strategy = if ($null -eq $entry.strategy) { 'fixed' } else { $entry.strategy }
    if ($strategy -notin 'fixed', 'latest') { throw "Invalid strategy '$strategy' for $Engine in versions.json." }
    if ($entry.sha256 -notmatch '\A[0-9a-f]{64}\z' -or -not $entry.version) {
        throw "Set a fixed version and a 64-digit SHA-256 for $Engine in versions.json."
    }
    $release = @{ Version = $entry.version; Url = $entry.url; Archive = $entry.archive; Sha256 = $entry.sha256 }
    if ($strategy -eq 'latest') {
        if ($LocalArchive) { throw 'Local archives require the fixed strategy so they can be checked against the pinned SHA-256.' }
        if ($entry.repository -notmatch '\A[\w.-]+/[\w.-]+\z' -or -not $entry.asset_pattern) {
            throw "Set a GitHub owner/repository and an asset_pattern for $Engine in versions.json."
        }
        Write-Warning "$Engine latest trusts live GitHub Releases metadata for new assets. Use fixed with an independently checked SHA-256 for a reproducible install."
        $headers = @{ Accept = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28' }
        $api = "https://api.github.com/repos/$($entry.repository)/releases"
        $asset = $null
        # Match the Windows package, even when a newer release only contains source or Python assets.
        for ($page = 1; -not $asset; $page++) {
            $pageReleases = Invoke-RestMethod -Uri "${api}?per_page=30&page=$page" -Headers $headers -TimeoutSec 30 -MaximumRedirection 0
            foreach ($published in $pageReleases) {
                if ($published.draft -or ($published.prerelease -and -not $entry.include_prerelease)) { continue }
                $matchingAssets = @($published.assets | Where-Object { $_.state -eq 'uploaded' -and $_.name -like $entry.asset_pattern })
                if ($matchingAssets.Count -gt 1) { throw "Several assets match '$($entry.asset_pattern)' at $($published.tag_name). Refine the pattern in versions.json." }
                if ($matchingAssets.Count -eq 1) {
                    $asset = $matchingAssets[0]
                    $release.Version = $published.tag_name
                    break
                }
            }
            if (@($pageReleases).Count -lt 30) { break }
        }
        if (-not $asset) { throw "No published Windows archive matching '$($entry.asset_pattern)' found in $($entry.repository)." }
        $tag = [Uri]::EscapeDataString($release.Version)
        $name = [Uri]::EscapeDataString($asset.name)
        $officialUrl = "https://github.com/$($entry.repository)/releases/download/$tag/$name"
        if ($asset.browser_download_url -ine $officialUrl) { throw "Unexpected release asset URL: $($asset.browser_download_url)" }
        $release.Url = $officialUrl
        $release.Archive = $asset.name
        if ($release.Version -ceq $entry.version -and $release.Archive -ceq $entry.archive) {
            $release.Sha256 = $entry.sha256
        } elseif ($asset.digest -match '\Asha256:([0-9a-f]{64})\z') {
            $release.Sha256 = $Matches[1]
        } else {
            throw "GitHub has no SHA-256 for $($asset.name). Verify the digest independently and pin the release in versions.json."
        }
    }
    if ($release.Archive -notmatch '\A[\w.-]+\.zip\z' -or
        -not [Uri]::IsWellFormedUriString($release.Url, [UriKind]::Absolute) -or ([Uri]$release.Url).Scheme -ne 'https') {
        throw "Invalid ZIP name or HTTPS download URL for $Engine in versions.json."
    }
    return $release
}

function Install-IUKSetupPayload([string]$Engine, [string]$ExePath, [string]$Expanded, [string]$BinDir) {
    $backup = Join-Path $BinDir ("$Engine-backup-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8))
    $payload = Split-Path -Parent $ExePath
    if ($Engine -eq 'realesrgan_ncnn') {
        # Preserve existing bin and models paths used by config.json and custom models.
        $modelDir = Join-Path $PSScriptRoot 'models'
        $models = @(Get-ChildItem -LiteralPath $Expanded -Recurse -File | Where-Object { $_.Extension -in '.param', '.bin' })
        $pairs = @($models | Group-Object BaseName)
        if (-not $pairs.Count) { throw 'Real-ESRGAN archive contains no models.' }
        foreach ($pair in $pairs) {
            if ($pair.Count -ne 2 -or '.param' -notin $pair.Group.Extension -or '.bin' -notin $pair.Group.Extension) {
                throw "Incomplete or duplicate Real-ESRGAN model pair: $($pair.Name)"
            }
        }
        $files = @(Get-Item -LiteralPath $ExePath) + @(Get-ChildItem -LiteralPath $payload -Filter '*.dll' -File)
        New-Item -ItemType Directory -Force -Path $modelDir | Out-Null
        $installed = [System.Collections.Generic.List[object]]::new()
        try {
            foreach ($file in ($files + $models)) {
                $subdir = if ($file.Extension -in '.param', '.bin') { 'models' } else { 'bin' }
                $target = Join-Path $PSScriptRoot $subdir $file.Name
                $saved = $null
                if (Test-Path -LiteralPath $target) {
                    $savedDir = Join-Path $backup $subdir
                    New-Item -ItemType Directory -Force -Path $savedDir | Out-Null
                    $saved = Join-Path $savedDir $file.Name
                    [IO.File]::Replace($file.FullName, $target, $saved)
                } else {
                    [IO.File]::Move($file.FullName, $target)
                }
                $installed.Add(@{ Target = $target; Saved = $saved })
            }
        } catch {
            for ($i = $installed.Count - 1; $i -ge 0; $i--) {
                $file = $installed[$i]
                try {
                    if ($file.Saved) { [IO.File]::Copy($file.Saved, $file.Target, $true) }
                    else { [IO.File]::Delete($file.Target) }
                } catch { Write-Warning "Could not restore $($file.Target). Backup: $backup. $_" }
            }
            throw
        }
        $destination = Join-Path $BinDir 'realesrgan-ncnn-vulkan.exe'
    } else {
        $destination = Join-Path $BinDir $Engine
        if ($Engine -eq 'magpie') {
            $oldConfig = Join-Path $destination 'config'
            if (Test-Path -LiteralPath $oldConfig -PathType Container) {
                Copy-Item -LiteralPath $oldConfig -Destination $payload -Recurse -Force
            }
            # Keep custom effects/includes; the full backup also retains modified official shaders.
            $oldEffects = Join-Path $destination 'effects'
            if (Test-Path -LiteralPath $oldEffects -PathType Container) {
                foreach ($file in Get-ChildItem -LiteralPath $oldEffects -Recurse -File) {
                    $target = Join-Path $payload 'effects' ([IO.Path]::GetRelativePath($oldEffects, $file.FullName))
                    if (-not (Test-Path -LiteralPath $target)) {
                        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
                        [IO.File]::Copy($file.FullName, $target)
                    }
                }
            }
        }
        if (Test-Path -LiteralPath $destination) { [IO.Directory]::Move($destination, $backup) }
        try {
            [IO.Directory]::Move($payload, $destination)
        } catch {
            if (Test-Path -LiteralPath $backup -PathType Container) { [IO.Directory]::Move($backup, $destination) }
            throw
        }
    }
    if (Test-Path -LiteralPath $backup) { Write-Host "Previous installation backed up: $backup" }
    return $destination
}

function Install-IUKEngine([string]$Engine, [string]$LocalArchive) {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $exeNames = @{
        realesrgan_ncnn = 'realesrgan-ncnn-vulkan.exe'
        anime4kcpp = 'ac_cli.exe'
        magpie = 'Magpie.exe'
        realcugan = 'realcugan-ncnn-vulkan.exe'
    }
    if ($LocalArchive -and -not (Test-Path -LiteralPath $LocalArchive -PathType Leaf)) {
        throw "Local archive does not exist: $LocalArchive"
    }
    $release = Resolve-IUKSetupRelease $Engine $LocalArchive
    $binDir = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'bin'))
    [void][IO.Directory]::CreateDirectory($binDir)
    $stage = Join-Path $binDir ('setup-' + [guid]::NewGuid().ToString('N'))
    $lock = $null
    try {
        try {
            $lock = [IO.File]::Open((Join-Path $binDir '.setup.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        } catch [IO.IOException] {
            throw "Could not acquire the installation lock in $binDir. Check for another Setup process. $_"
        }
        [void][IO.Directory]::CreateDirectory($stage)
        $archive = Join-Path $stage $release.Archive
        if ($LocalArchive) {
            Copy-Item -LiteralPath $LocalArchive -Destination $archive
        } else {
            Write-Host "Downloading $Engine $($release.Version)..."
            Invoke-WebRequest -Uri $release.Url -OutFile $archive -TimeoutSec 300 -UserAgent 'ImageUpscaleKit Setup'
        }
        $actualHash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
        if ($actualHash -ine $release.Sha256) {
            throw "$Engine archive SHA-256 mismatch. Expected $($release.Sha256), received $actualHash."
        }
        $expanded = Join-Path $stage 'expanded'
        Expand-Archive -LiteralPath $archive -DestinationPath $expanded
        $exe = @(Get-ChildItem -LiteralPath $expanded -Recurse -Filter $exeNames[$Engine] -File)
        if ($exe.Count -ne 1) { throw "Expected one $($exeNames[$Engine]) in $($release.Archive), found $($exe.Count)." }
        if ($Engine -eq 'magpie') {
            . (Join-Path $PSScriptRoot 'MagpieHelpers.ps1')
            if (-not (Test-IUKMagpieScreenshotHotkey $exe[0].VersionInfo.FileVersion)) {
                throw 'Magpie must support the v0.13 native screenshot shortcut. Pin a compatible release in versions.json.'
            }
            if (-not @(Get-IUKMagpieEffects (Join-Path $exe[0].DirectoryName 'effects')).Count) {
                throw 'Magpie archive contains no HLSL effects.'
            }
            $current = Join-Path $binDir 'magpie' $exeNames[$Engine]
            $running = @(Get-Process -Name Magpie -ErrorAction SilentlyContinue)
            try {
                foreach ($process in $running) {
                    if (-not $process.HasExited -and (-not $process.Path -or $process.Path -eq $current)) {
                        throw 'Close Magpie before upgrading the portable installation.'
                    }
                }
            } finally {
                foreach ($process in $running) { $process.Dispose() }
            }
        }
        if ($Engine -eq 'realcugan') {
            foreach ($model in 'models-se', 'models-pro', 'models-nose') {
                if (-not (Test-Path -LiteralPath (Join-Path $exe[0].DirectoryName $model) -PathType Container)) {
                    throw "Real-CUGAN archive is missing $model."
                }
            }
        }
        $installed = Install-IUKSetupPayload $Engine $exe[0].FullName $expanded $binDir
        Write-Host "Installed $Engine $($release.Version) (SHA-256 verified) at $installed" -ForegroundColor Green
    } finally {
        if ($stage.StartsWith($binDir + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($lock) { $lock.Dispose() }
    }
}
