function Get-IUKGuiBackendState([string]$Engine, $Config) {
    $configuredPath = switch ($Engine) {
        'anime4kcpp' { $Config.anime4kcpp.backend_path ?? 'bin\anime4kcpp\ac_cli.exe' }
        'ncnn' { $Config.ncnn.backend_path }
        'magpie' { $Config.magpie.exe_path }
        'realcugan' { 'bin\realcugan\realcugan-ncnn-vulkan.exe' }
    }
    try {
        $backendPath = Resolve-IUKPath $configuredPath
        if ($backendPath -and (Test-Path -LiteralPath $backendPath -PathType Leaf -ErrorAction Stop)) {
            return @{ Ready = $true; Path = $backendPath; Status = '已安装' }
        }
        $detail = if ($backendPath) { "找不到 $backendPath。" } else { '配置中缺少后端路径。' }
        return @{
            Ready = $false
            Status = '未安装'
            Message = "$detail 请点击「安装/修复后端」，或运行 Setup.cmd -Engine $($Engine)。"
        }
    } catch {
        return @{ Ready = $false; Status = '路径无效'; Message = "请检查 config.json 中 $Engine 的后端路径。" }
    }
}

$refreshBackendStatus = {
    $parts = @(
        "ACNet: $((Get-IUKGuiBackendState 'anime4kcpp' $state.Config).Status)",
        "NCNN: $((Get-IUKGuiBackendState 'ncnn' $state.Config).Status)",
        "Magpie: $((Get-IUKGuiBackendState 'magpie' $state.Config).Status)"
    )
    if ($Script:IUKHasRealCugan) {
        $parts += "Real-CUGAN: $((Get-IUKGuiBackendState 'realcugan' $state.Config).Status)"
    }
    if ($Script:IUKHasComfy) {
        $parts += if ($state.PluginPanels.ContainsKey('comfyui')) { 'ComfyUI: 可配置' } else { 'ComfyUI: 面板不可用' }
    }
    $lblBackendStatus.Text = ($parts -join '   |   ') + "`r`n未安装的引擎可通过「安装/修复后端」安装。"
}

$getRunIssue = {
    param([string]$Engine)
    if ($Engine -in 'comfyui', 'realcugan' -and -not $state.PluginPanels.ContainsKey($Engine)) {
        return "无法加载 $Engine 设置面板。请确认 gui 目录中的面板脚本完整。"
    }
    if ($Engine -ne 'comfyui') {
        return (Get-IUKGuiBackendState $Engine $state.Config).Message
    }
}

$btnSetup.Add_Click({
    $engine = $cmbEngine.Text
    if ($engine -eq 'comfyui') {
        [System.Windows.Forms.MessageBox]::Show($form, '请在 ComfyUI 面板测试连接，或选择本机安装目录。安装步骤见 docs/ComfyUI-Setup-CUDA-XPU.md。', '配置 ComfyUI') | Out-Null
        return
    }
    try {
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = 'pwsh.exe'
        $psi.WorkingDirectory = $Root
        $psi.UseShellExecute = $true
        foreach ($argument in @('-NoProfile', '-File', (Join-Path $Root 'Setup.ps1'), '-Engine', $engine)) {
            [void]$psi.ArgumentList.Add($argument)
        }
        $process = [System.Diagnostics.Process]::Start($psi)
        try {
            $process.WaitForExit()
            if ($process.ExitCode -ne 0) {
                throw "安装程序退出码为 $($process.ExitCode)。可在终端运行 Setup.cmd -Engine $engine 查看安装详情。"
            }
        } finally { $process.Dispose() }
        $state.Config = Load-IUKGuiConfig
        & $refreshAcModels
        & $refreshNcnnModels
        & $refreshMagpie
    } catch {
        [System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '安装/修复后端失败') | Out-Null
    } finally { & $refreshBackendStatus }
})
