function Resolve-IUKPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    return Resolve-IUKFilePath $Path $Root
}

function Load-IUKGuiConfig($Config = (Get-IUKConfig -Root $Root)) {
    $loaded = $Config.Shared
    if (-not $loaded.anime4kcpp) {
        $loaded | Add-Member -NotePropertyName anime4kcpp -NotePropertyValue ([pscustomobject]@{
            backend_path = 'bin\anime4kcpp\ac_cli.exe'
            model = 'acnet-legacy-gan'
            processor = 'auto'
            device = 0
        })
    }
    if (-not $loaded.anime4kcpp.PSObject.Properties['existing_output']) {
        $loaded.anime4kcpp | Add-Member -NotePropertyName existing_output -NotePropertyValue 'rename'
    }
    if (-not $loaded.anime4kcpp.PSObject.Properties['batch_size']) {
        $loaded.anime4kcpp | Add-Member -NotePropertyName batch_size -NotePropertyValue 16
    }
    if (-not $loaded.PSObject.Properties['ui']) {
        $loaded | Add-Member -NotePropertyName ui -NotePropertyValue ([pscustomobject]@{
            window_width = 1380
            window_height = 840
            fail_policy = 'continue'
            auto_output = $true
        })
    } else {
        if (-not $loaded.ui.PSObject.Properties['window_width']) { $loaded.ui | Add-Member window_width 1380 }
        if (-not $loaded.ui.PSObject.Properties['window_height']) { $loaded.ui | Add-Member window_height 840 }
        if (-not $loaded.ui.PSObject.Properties['fail_policy']) { $loaded.ui | Add-Member fail_policy 'continue' }
        if (-not $loaded.ui.PSObject.Properties['auto_output']) { $loaded.ui | Add-Member auto_output $true }
    }
    return $loaded
}

function Get-IUKGuiOutputDirectory($Config) {
    $localOutput = $Config.Local.ui.output_dir
    if ($null -ne $localOutput) { return $localOutput }
    return [string]$Config.Shared.ui.output_dir
}

$collectOptions = {
    $existPolicy = $existKeys[[Math]::Max(0, $cmbExist.SelectedIndex)]
    $ncnnTile = 0
    [void][int]::TryParse($txtNcnnTile.Text, [ref]$ncnnTile)
    $opts = @{
        Engine = $cmbEngine.Text
        AcModel = $cmbAcModel.Text
        AcProcessor = $cmbAcProc.Text
        AcDevice = [int]$numAcDev.Value
        AcBatchSize = [int]$numAcBatch.Value
        ExistingOutput = $existPolicy
        NcnnModel = $cmbNcnnModel.Text
        NcnnScale = $cmbNcnnScale.Text
        NcnnTile = [Math]::Max(0, $ncnnTile)
        NcnnGpu = $txtNcnnGpu.Text
        NcnnThreads = $txtNcnnThreads.Text
        NcnnTta = $chkNcnnTta.Checked
        MagpieSelectionType = $cmbMagType.Text
        MagpieMode = $cmbMagMode.Text
        MagpieFamily = $cmbMagMode.Text
        MagpieTier = $cmbMagTier.Text
        MagpieEffect = $cmbMagRaw.Text
        MagpieScale = $cmbMagScale.Text
    }
    $getPluginOptions = $state.PluginPanels[$opts.Engine].GetOptions
    if ($getPluginOptions) {
        foreach ($entry in (& $getPluginOptions).GetEnumerator()) {
            $opts[$entry.Key] = $entry.Value
        }
    }
    if ($opts.Engine -eq 'realcugan') {
        $opts.RealCuganFormat = $state.Config.ncnn.format ?? 'png'
    }
    return $opts
}

$saveCurrentConfig = {
    $localSaved = $false
    try {
        $config = Get-IUKConfig -Root $Root
        $c = Load-IUKGuiConfig $config
        $opts = & $collectOptions
        $c.engine = $cmbEngine.Text
        $c.anime4kcpp.model = $cmbAcModel.Text
        $c.anime4kcpp.processor = $cmbAcProc.Text
        $c.anime4kcpp.device = [int]$numAcDev.Value
        $c.anime4kcpp.batch_size = [int]$numAcBatch.Value
        $c.anime4kcpp.existing_output = $existKeys[[Math]::Max(0, $cmbExist.SelectedIndex)]
        if ($cmbNcnnModel.Text) { $c.ncnn.model = $cmbNcnnModel.Text }
        $c.ncnn.scale = $cmbNcnnScale.Text
        $c.ncnn.tile = $opts.NcnnTile
        $c.ncnn.gpu = $txtNcnnGpu.Text
        $c.ncnn.threads = $txtNcnnThreads.Text
        $c.ncnn.tta = $chkNcnnTta.Checked
        $c.magpie.selection_type = $cmbMagType.Text
        if ($cmbMagMode.Text -and $cmbMagType.Text -in 'family', 'mode') {
            $c.magpie | Add-Member -NotePropertyName $cmbMagType.Text -NotePropertyValue $cmbMagMode.Text -Force
        }
        if ($cmbMagTier.Text) { $c.magpie | Add-Member -NotePropertyName tier -NotePropertyValue $cmbMagTier.Text -Force }
        if ($cmbMagRaw.Text) { $c.magpie | Add-Member -NotePropertyName raw_effect -NotePropertyValue $cmbMagRaw.Text -Force }
        $c.magpie | Add-Member -NotePropertyName target_scale -NotePropertyValue $cmbMagScale.Text -Force
        $c.ui.window_width = $form.Width
        $c.ui.window_height = $form.Height
        $c.ui.fail_policy = if ($cmbFail.SelectedIndex -eq 1) { 'stop' } else { 'continue' }
        $c.ui.auto_output = $chkAutoOut.Checked
        $outputDir = $txtOutDir.Text.Trim()
        $localOutput = $config.Local.ui.output_dir
        if ($outputDir -cne [string]$localOutput) {
            if ($config.LocalReadError) {
                throw '无法读取 config.local.json。请先修复该文件，再保存本机输出目录。'
            }
            $config.Local | Add-Member -NotePropertyName ui -NotePropertyValue ([pscustomobject]@{ output_dir = $outputDir }) -Force
            $null = Save-IUKLocalConfig -LocalCfg $config.Local -Root $Root
            $localSaved = $true
        }
        $c.ui.PSObject.Properties.Remove('output_dir')
        Save-IUKSharedConfig -SharedCfg $c -Root $Root
        $state.Config = $c
        return $true
    } catch {
        $detail = $_.Exception.Message
        if ($localSaved) { $detail = "本机输出目录已保存。共享设置保存失败。" + [Environment]::NewLine + $detail }
        [System.Windows.Forms.MessageBox]::Show($form, $detail, '保存配置失败') | Out-Null
        return $false
    }
}
