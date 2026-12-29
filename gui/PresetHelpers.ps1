function Get-IUKNcnnModels([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return @() }
    @(Get-ChildItem -LiteralPath $Dir -Filter '*.param' -File |
        Where-Object { Test-Path -LiteralPath (Join-Path $Dir ($_.BaseName + '.bin')) } |
        ForEach-Object BaseName | Sort-Object -Unique)
}

function Get-IUKQuickPresets([string]$KitRoot) {
    $presets = [System.Collections.Generic.List[pscustomobject]]::new()
    [void]$presets.Add([pscustomobject]@{ Label = '动漫 2x 快速 (ACNet GAN)'; Engine = 'anime4kcpp'; Model = 'acnet-legacy-gan'; Scale = '2' })
    [void]$presets.Add([pscustomobject]@{ Label = '动漫 2x 降噪 (ACNet HDN1)'; Engine = 'anime4kcpp'; Model = 'acnet-legacy-hdn1'; Scale = '2' })
    [void]$presets.Add([pscustomobject]@{ Label = '动漫 4x 锐利 (Real-ESRGAN Anime)'; Engine = 'ncnn'; Model = 'realesrgan-x4plus-anime'; Scale = '4' })
    [void]$presets.Add([pscustomobject]@{ Label = '通用 4x 超分 (Real-ESRGAN)'; Engine = 'ncnn'; Model = 'realesrgan-x4plus'; Scale = '4' })
    if ($Script:IUKHasRealCugan) {
        [void]$presets.Add([pscustomobject]@{ Label = 'Real-CUGAN 动漫 2x'; Engine = 'realcugan'; Model = 'models-se'; Scale = '2'; NoiseLevel = '-1' })
        [void]$presets.Add([pscustomobject]@{ Label = 'Real-CUGAN 动漫 4x'; Engine = 'realcugan'; Model = 'models-se'; Scale = '4'; NoiseLevel = '-1' })
    }
    [void]$presets.Add([pscustomobject]@{ Label = 'MagpieFX ACNet HLSL'; Engine = 'magpie'; SelectionType = 'family'; Family = 'ACNet'; Tier = 'Default' })
    [void]$presets.Add([pscustomobject]@{ Label = 'MagpieFX Lanczos x2'; Engine = 'magpie'; SelectionType = 'mode'; Mode = 'Lanczos'; Tier = '2x' })
    [void]$presets.Add([pscustomobject]@{ Label = 'MagpieFX ArtCNN 动漫 2x'; Engine = 'magpie'; SelectionType = 'mode'; Mode = 'ArtCNN'; Scale = '2' })
    [void]$presets.Add([pscustomobject]@{ Label = 'MagpieFX Anime4K 动漫 2x'; Engine = 'magpie'; SelectionType = 'family'; Family = 'Anime4K\Anime4K_Upscale'; Tier = 'VL'; Scale = '2' })

    if ($Script:IUKHasComfy -and (Get-Command 'Get-IUKComfyPresets' -ErrorAction SilentlyContinue)) {
        foreach ($preset in Get-IUKComfyPresets -Root $KitRoot) {
            [void]$presets.Add([pscustomobject]@{
                Label = "ComfyUI: $($preset.Name)"
                Engine = 'comfyui'
                ComfyPreset = $preset.Id
            })
        }
    }

    $profileScript = Join-Path $KitRoot 'src\PresetProfiles.ps1'
    if (Test-Path -LiteralPath $profileScript -PathType Leaf) {
        try {
            $ErrorActionPreference = 'Stop'
            . $profileScript
            if (Get-Command 'Get-IUKPresetStore' -CommandType Function -ErrorAction SilentlyContinue) {
                $store = Get-IUKPresetStore -StorePath (Join-Path $KitRoot 'presets.json')
                foreach ($profile in $store.Values) {
                    $config = $profile.Config
                    $engine = [string]$config['engine']
                    $settings = switch ($engine) {
                        'anime4kcpp' { $config['anime4kcpp'] }
                        'ncnn' { $config['ncnn'] }
                        'realcugan' {
                            if ($Script:IUKHasRealCugan) { $config['realcugan'] ?? $config['ncnn'] }
                        }
                        'magpie' { $config['magpie'] }
                    }
                    if ($null -eq $settings) { continue }

                    $model = [string]$settings['model']
                    if ($engine -eq 'realcugan' -and -not $model -and $settings['model_dir']) {
                        $model = Split-Path -Leaf ([string]$settings['model_dir'])
                    }
                    $scale = if ($engine -eq 'magpie') { $settings['target_scale'] } else { $settings['scale'] }
                    [void]$presets.Add([pscustomobject]@{
                        Label = "[Preset] $($profile.Name)"
                        Engine = $engine
                        Model = $model
                        Scale = [string]$scale
                        NoiseLevel = [string]$settings['noise_level']
                        SelectionType = [string]$settings['selection_type']
                        Family = [string]$settings['family']
                        Mode = [string]$settings['mode']
                        Tier = [string]$settings['tier']
                        ProfileSettings = $settings
                    })
                }
            }
        } catch {
            Write-Verbose "Could not load quick preset profiles: $($_.Exception.Message)"
        }
    }
    return $presets.ToArray()
}

$modeFile = { Resolve-IUKPath ($state.Config.magpie.mode_file ?? 'magpie_modes.json') }
$magConfigFile = {
    if ($state.Config.magpie.config_file) { Resolve-IUKPath ([string]$state.Config.magpie.config_file) }
    else { Join-Path (Split-Path -Parent (Resolve-IUKPath ([string]$state.Config.magpie.exe_path))) 'config\config.json' }
}
$effectsDir = {
    if ($state.Config.magpie.effects_dir) { Resolve-IUKPath $state.Config.magpie.effects_dir }
    else { Join-Path (Split-Path -Parent (Resolve-IUKPath $state.Config.magpie.exe_path)) 'effects' }
}

$refreshAcModels = {
    $wanted = if ($cmbAcModel.Text) { $cmbAcModel.Text } else { [string]$state.Config.anime4kcpp.model }
    $cmbAcModel.Items.Clear()
    $backend = Get-IUKGuiBackendState 'anime4kcpp' $state.Config
    if ($backend.Ready) {
        try {
            $listing = & $backend.Path --lm 2>&1
            if ($LASTEXITCODE -eq 0) {
                foreach ($line in $listing) {
                    if ([string]$line -match '^  ([\w-]+):\s*$') { [void]$cmbAcModel.Items.Add($Matches[1]) }
                }
            }
        } catch {}
    }
    if ($cmbAcModel.Items.Count -eq 0) {
        $cmbAcModel.Items.AddRange(@('acnet-legacy-gan', 'acnet-legacy-hdn0', 'acnet-legacy-hdn1', 'acnet-legacy-hdn2', 'acnet-legacy-hdn3', 'acnet-f8b4', 'acnet-f8b8', 'arnet-f8b16', 'artcnn-c4f16', 'fsrcnnx-f8b4'))
    }
    if ($cmbAcModel.Items.Contains($wanted)) { $cmbAcModel.SelectedItem = $wanted }
    elseif ($cmbAcModel.Items.Count -gt 0) { $cmbAcModel.SelectedIndex = 0 }
}

$refreshNcnnModels = {
    $wanted = if ($cmbNcnnModel.Text) { $cmbNcnnModel.Text } else { [string]$state.Config.ncnn.model }
    $cmbNcnnModel.Items.Clear()
    foreach ($m in Get-IUKNcnnModels (Resolve-IUKPath $state.Config.ncnn.model_dir)) { [void]$cmbNcnnModel.Items.Add($m) }
    if ($cmbNcnnModel.Items.Count -eq 0) {
        $cmbNcnnModel.Items.AddRange(@('realesrgan-x4plus-anime', 'realesrgan-x4plus'))
    }
    if ($cmbNcnnModel.Items.Contains($wanted)) { $cmbNcnnModel.SelectedItem = $wanted }
    elseif ($cmbNcnnModel.Items.Count -gt 0) { $cmbNcnnModel.SelectedIndex = 0 }
}

$updateMagpiePreview = {
    try {
        if ($cmbMagType.Text -eq 'effect') {
            $txtMagPreview.Text = "单个 HLSL（原生执行）`r`n$($cmbMagRaw.Text)"
            return
        }
        if (-not $cmbMagMode.Text) { $txtMagPreview.Text = ''; return }
        $ed = & $effectsDir
        $cf = & $magConfigFile
        $mf = & $modeFile
        if ($cmbMagType.Text -eq 'family') {
            $fx = @(Resolve-IUKFamilyEffect $cmbMagMode.Text $cmbMagTier.Text $ed)
            $txtMagPreview.Text = "模型族: $($cmbMagMode.Text) | 档位: $($cmbMagTier.Text)`r`nEffect: $($fx[0].name)"
            return
        }
        $src = Get-IUKModeSourceLabel $cf $mf $cmbMagMode.Text
        $fx = @(Resolve-IUKUnifiedModeEffects $cf $mf $cmbMagMode.Text $cmbMagTier.Text $ed)
        $lines = @("来源: $src | 档位: $($cmbMagTier.Text)")
        foreach ($e in $fx) { $lines += "  $($e.name)" }
        $txtMagPreview.Text = $lines -join "`r`n"
    } catch {
        $txtMagPreview.Text = $_.Exception.Message
    }
}

$refreshMagpieTiers = {
    $cmbMagTier.Items.Clear()
    if (-not $cmbMagMode.Text -or $cmbMagType.Text -eq 'effect') { return }
    $ed = & $effectsDir; $cf = & $magConfigFile; $mf = & $modeFile
    $ts = if ($cmbMagType.Text -eq 'family') { @(Get-IUKFamilyTiers $cmbMagMode.Text $ed) } else { @(Get-IUKUnifiedModeTiers $cf $mf $cmbMagMode.Text $ed) }
    foreach ($t in $ts) { [void]$cmbMagTier.Items.Add($t) }
    $want = [string]$state.Config.magpie.tier
    if ($cmbMagTier.Items.Contains($want)) { $cmbMagTier.SelectedItem = $want }
    elseif ($cmbMagTier.Items.Count -gt 0) { $cmbMagTier.SelectedIndex = 0 }
}

$refreshMagpie = {
    $ed = & $effectsDir; $cf = & $magConfigFile; $mf = & $modeFile
    $cmbMagMode.Items.Clear()
    if ($cmbMagType.Text -eq 'family') {
        foreach ($f in @(Get-IUKMagpieFamilies $ed)) { [void]$cmbMagMode.Items.Add([string]$f.Family) }
        $want = [string]$state.Config.magpie.family
    } else {
        foreach ($m in @(Get-IUKUnifiedModeNames $cf $mf)) { [void]$cmbMagMode.Items.Add($m) }
        $want = [string]$state.Config.magpie.mode
    }
    if ($cmbMagMode.Items.Contains($want)) { $cmbMagMode.SelectedItem = $want }
    elseif ($cmbMagMode.Items.Count -gt 0) { $cmbMagMode.SelectedIndex = 0 }

    $cmbMagRaw.Items.Clear()
    foreach ($e in Get-IUKMagpieEffects $ed) { [void]$cmbMagRaw.Items.Add($e) }
    if ($cmbMagRaw.Items.Contains([string]$state.Config.magpie.raw_effect)) { $cmbMagRaw.SelectedItem = [string]$state.Config.magpie.raw_effect }
    elseif ($cmbMagRaw.Items.Count -gt 0) { $cmbMagRaw.SelectedIndex = 0 }

    $cmbMagRaw.Enabled = ($cmbMagType.Text -eq 'effect')
    $cmbMagMode.Enabled = ($cmbMagType.Text -ne 'effect')
    $cmbMagTier.Enabled = ($cmbMagType.Text -ne 'effect')
    & $refreshMagpieTiers
    & $updateMagpiePreview
}

$applyPreset = {
    $idx = $cmbPreset.SelectedIndex
    if ($idx -lt 0 -or $idx -ge $state.Presets.Count) { return }
    $p = $state.Presets[$idx]
    if ($cmbEngine.Items.Contains($p.Engine)) {
        $cmbEngine.SelectedItem = $p.Engine
    }
    $settings = $p.PSObject.Properties['ProfileSettings']?.Value
    if ($p.Engine -eq 'anime4kcpp') {
        if ($p.Model -and $cmbAcModel.Items.Contains($p.Model)) { $cmbAcModel.SelectedItem = $p.Model }
        if ($null -ne $settings) {
            $processor = [string]$settings['processor']
            if ($cmbAcProc.Items.Contains($processor)) { $cmbAcProc.SelectedItem = $processor }
            if ($null -ne $settings['device']) {
                $numAcDev.Value = [Math]::Clamp([decimal]$settings['device'], $numAcDev.Minimum, $numAcDev.Maximum)
            }
            if ($null -ne $settings['batch_size']) {
                $numAcBatch.Value = [Math]::Clamp([decimal]$settings['batch_size'], $numAcBatch.Minimum, $numAcBatch.Maximum)
            }
            $existingIndex = [Array]::IndexOf($existKeys, [string]$settings['existing_output'])
            if ($existingIndex -ge 0) { $cmbExist.SelectedIndex = $existingIndex }
        }
    } elseif ($p.Engine -eq 'ncnn') {
        if ($p.Model -and $cmbNcnnModel.Items.Contains($p.Model)) { $cmbNcnnModel.SelectedItem = $p.Model }
        if ($p.Scale -and $cmbNcnnScale.Items.Contains($p.Scale)) { $cmbNcnnScale.SelectedItem = $p.Scale }
        if ($null -ne $settings) {
            if ($null -ne $settings['tile']) { $txtNcnnTile.Text = [string]$settings['tile'] }
            if ($null -ne $settings['gpu']) { $txtNcnnGpu.Text = [string]$settings['gpu'] }
            if ($null -ne $settings['threads']) { $txtNcnnThreads.Text = [string]$settings['threads'] }
            if ($null -ne $settings['tta']) { $chkNcnnTta.Checked = [bool]$settings['tta'] }
        }
    } elseif ($p.Engine -eq 'realcugan' -and $state.PluginPanels.ContainsKey('realcugan')) {
        $panel = $state.PluginPanels['realcugan'].Context
        if ($p.Model -and $panel.CmbModel.Items.Contains($p.Model)) { $panel.CmbModel.SelectedItem = $p.Model }
        if ($p.Scale -and $panel.CmbScale.Items.Contains($p.Scale)) { $panel.CmbScale.SelectedItem = $p.Scale }
        if ($p.NoiseLevel -and $panel.CmbNoise.Items.Contains($p.NoiseLevel)) { $panel.CmbNoise.SelectedItem = $p.NoiseLevel }
    } elseif ($p.Engine -eq 'magpie') {
        if ($p.SelectionType) { $cmbMagType.SelectedItem = $p.SelectionType }
        & $refreshMagpie
        $target = if ($p.SelectionType -eq 'family') { $p.Family } else { $p.Mode }
        if ($target -and $cmbMagMode.Items.Contains($target)) { $cmbMagMode.SelectedItem = $target }
        & $refreshMagpieTiers
        if ($p.Tier -and $cmbMagTier.Items.Contains($p.Tier)) { $cmbMagTier.SelectedItem = $p.Tier }
        if ($null -ne $settings -and $cmbMagType.Text -eq 'effect') {
            $effect = [string]$settings['raw_effect']
            if ($cmbMagRaw.Items.Contains($effect)) { $cmbMagRaw.SelectedItem = $effect }
        }
        $scale = if ($p.Scale) { $p.Scale } else { 'auto' }
        if ($cmbMagScale.Items.Contains($scale)) { $cmbMagScale.SelectedItem = $scale }
        & $updateMagpiePreview
    } elseif ($p.Engine -eq 'comfyui' -and $state.PluginPanels.ContainsKey('comfyui')) {
        if ($p.ComfyPreset -and $state.PluginPanels['comfyui'].SelectPreset) {
            & $state.PluginPanels['comfyui'].SelectPreset $p.ComfyPreset
        }
    }
    & $updateEnginePanels
}
