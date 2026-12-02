$pollTimer = [System.Windows.Forms.Timer]::new()
$pollTimer.Interval = 100

$getQueueInvocation = {
    param($Item, $Options, [hashtable]$UsedPaths, [switch]$DryRun)
    $outDir = if ($chkAutoOut.Checked) { '' } else { $txtOutDir.Text.Trim() }
    $format = if ($Options.Engine -eq 'realcugan') { $Options.RealCuganFormat } else { $state.Config.ncnn.format }
    $outputParams = @{
        InputPath = $Item.InputPath
        OutputDir = $outDir
        Engine = $Options.Engine
        Suffix = [string]$state.Config.output_suffix
        Format = [string]$format
        ExistingPolicy = $Options.ExistingOutput
        UsedPaths = $UsedPaths
    }
    $outputPath = Resolve-IUKItemOutputPath @outputParams
    $launchItem = @{ InputPath = $Item.InputPath; OutputPath = $outputPath }
    return @{
        OutputPath = $outputPath
        Arguments = @(Build-IUKUpscaleArguments -UpscaleScriptPath (Join-Path $Root 'Upscale.ps1') -Item $launchItem -Options $Options -DryRun:$DryRun)
    }
}

$startNextPending = {
    $next = if (-not $state.StopRequested) {
        $state.Queue | Where-Object Status -eq '待处理' | Select-Object -First 1
    }
    if (-not $next) {
        $state.IsRunning = $false
        $state.CurrentItem = $null
        $pollTimer.Stop()
        & $refreshQueueUI
        return
    }

    try {
        $opts = & $collectOptions
        $issue = & $getRunIssue $opts.Engine
        if ($issue) { throw $issue }
        $invocation = & $getQueueInvocation $next $opts $state.UsedOutputPaths
        $next.Engine = $opts.Engine
        $next.OutputPath = $invocation.OutputPath
        $state.CurrentRunLog.Clear()
        $state.CurrentRunner = [ImageUpscaleKit.Execution.IukAsyncProcessRunner]::new('pwsh.exe', $invocation.Arguments, $Root)
    } catch {
        $next.Status = '失败'
        $next.ErrorMessage = $_.Exception.GetBaseException().Message
        $state.IsRunning = $false
        $state.CurrentItem = $null
        $pollTimer.Stop()
        & $showStatusLog "无法启动 - $($next.FileName)" $next.ErrorMessage -IsError
        & $refreshQueueUI
        return
    }
    $next.Status = '处理中'
    $next.ErrorMessage = ''
    $state.CurrentItem = $next
    & $showStatusLog "运行中 - $($next.FileName)" "引擎: $($opts.Engine)`r`n输入: $($next.InputPath)`r`n输出: $($next.OutputPath)"
    & $refreshQueueUI
    $pollTimer.Start()
}

$pollTimer.Add_Tick({
    $runner = $state.CurrentRunner
    $item = $state.CurrentItem
    if (-not $runner -or -not $item) {
        $pollTimer.Stop()
        return
    }
    $gotLines = $false
    foreach ($line in $runner.DrainOutput()) {
        [void]$state.CurrentRunLog.Add($line)
        $gotLines = $true
    }
    if ($gotLines -and -not $runner.HasExited) {
        & $showStatusLog "运行中 - $($item.FileName)" (($state.CurrentRunLog | Select-Object -Last 12) -join "`r`n")
    }
    if (-not $runner.HasExited) { return }

    foreach ($line in $runner.DrainOutput()) {
        [void]$state.CurrentRunLog.Add($line)
    }
    $exitCode = $runner.ExitCode
    $elapsed = [double]$runner.ElapsedMilliseconds
    $wasKilled = $runner.WasKilled
    $runner.Dispose()
    $state.CurrentRunner = $null
    $item.ElapsedMs = $elapsed

    if ($wasKilled) {
        $item.Status = '已取消'
        $item.ErrorMessage = '用户中止'
        $state.StopRequested = $true
        & $showStatusLog "已取消 - $($item.FileName)" '用户中止了当前任务。'
    } elseif ($exitCode -eq 0 -and (Test-Path -LiteralPath $item.OutputPath -PathType Leaf)) {
        $item.Status = '已完成'
        $state.LastResultPath = $item.OutputPath
        $state.LastOutputDir = Split-Path -Parent $item.OutputPath
        $resObj = [ImageUpscaleKit.UI.ComparatorResultItem]@{
            Id = [guid]::NewGuid().ToString('N')
            Label = '{0} ({1:F1}s)' -f $item.Engine, ($elapsed / 1000.0)
            Engine = $item.Engine
            FilePath = $item.OutputPath
            ElapsedMs = $elapsed
        }
        [void]$item.Results.Add($resObj)
        # Load completed result immediately if item is selected or comparator is showing it
        $previewError = if ($queueList.SelectedIndices.Count -eq 0 -or $state.Queue[$queueList.SelectedIndices[0]].Id -eq $item.Id) {
            & $loadQueueItemToComparator $item
        }
        & $showStatusLog "已完成 - $($item.FileName)" ("输出: {0}`r`n耗时: {1:F2}s" -f $item.OutputPath, ($elapsed / 1000.0)) -PreviewError $previewError
    } else {
        $item.Status = '失败'
        $nonEmpty = @($state.CurrentRunLog | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Last 20)
        $item.ErrorMessage = if ($nonEmpty.Count -gt 0) { $nonEmpty -join "`r`n" } else { "退出码: $exitCode（未捕获输出详情，请打开日志目录排查）" }
        & $showStatusLog "失败 - $($item.FileName)" $item.ErrorMessage -IsError
        if ($cmbFail.SelectedIndex -eq 1) {
            $state.StopRequested = $true
        }
    }

    $state.CurrentItem = $null
    & $refreshQueueUI
    & $startNextPending
})

$startQueueAction = {
    if ($state.IsRunning) { return }
    $sum = Get-IUKQueueSummary $state.Queue
    if ($sum.Pending -eq 0) {
        [System.Windows.Forms.MessageBox]::Show($form, '请先导入待处理的图片或文件夹。') | Out-Null
        return
    }
    $issue = & $getRunIssue $cmbEngine.Text
    if ($issue) {
        & $showStatusLog '后端不可用' $issue -IsError
        [System.Windows.Forms.MessageBox]::Show($form, $issue, '后端不可用') | Out-Null
        return
    }
    if (-not (& $saveCurrentConfig)) { return }
    $state.IsRunning = $true
    $state.StopRequested = $false
    $state.UsedOutputPaths = @{}
    & $startNextPending
}

$cancelPendingAction = {
    foreach ($q in $state.Queue) {
        if ($q.Status -eq '待处理') { $q.Status = '已取消' }
    }
    & $refreshQueueUI
}

$abortCurrentAction = {
    $state.StopRequested = $true
    if ($state.CurrentRunner) { $state.CurrentRunner.KillTree() }
}

$btnStart.Add_Click($startQueueAction)
$btnCancelPending.Add_Click($cancelPendingAction)
$btnAbort.Add_Click($abortCurrentAction)

$btnPreviewCommand.Add_Click({
    $item = if ($queueList.SelectedItems.Count) { $queueList.SelectedItems[0].Tag } else { $state.Queue | Select-Object -First 1 }
    if (-not $item) { return }
    try {
        $opts = & $collectOptions
        $invocation = & $getQueueInvocation $item $opts -DryRun
        $quoted = foreach ($argument in $invocation.Arguments) {
            "'" + $argument.Replace("'", "''") + "'"
        }
        & $showStatusLog "离线命令预览 - $($item.FileName)" ('& pwsh.exe ' + ($quoted -join ' '))
    } catch {
        & $showStatusLog '无法生成离线预览' $_.Exception.Message -IsError
    }
})

$form.Add_FormClosing({
    $pollTimer.Stop()
    if ($state.CurrentRunner) {
        $state.CurrentRunner.KillTree()
        $state.CurrentRunner.Dispose()
        $state.CurrentRunner = $null
    }
    $pollTimer.Dispose()
})
