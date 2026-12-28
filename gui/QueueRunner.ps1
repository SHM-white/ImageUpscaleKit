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

$cleanupBatchManifest = {
    if ($state.CurrentBatchManifestPath) {
        Remove-Item -LiteralPath $state.CurrentBatchManifestPath -ErrorAction SilentlyContinue
    }
    $state.CurrentBatchItems = $null
    $state.CurrentBatchManifestPath = $null
}

$startNextPending = {
    $pendingItems = @(if (-not $state.StopRequested) {
        $state.Queue | Where-Object Status -eq '待处理'
    })
    if ($pendingItems.Count -eq 0) {
        $state.IsRunning = $false
        $state.CurrentItem = $null
        $pollTimer.Stop()
        & $refreshQueueUI
        & $saveQueueStateSafe
        return
    }

    $next = $pendingItems[0]
    try {
        $opts = & $collectOptions
        $issue = & $getRunIssue $opts.Engine
        if ($issue) { throw $issue }

        if ($opts.Engine -eq 'comfyui' -and $pendingItems.Count -gt 1) {
            $outDir = if ($chkAutoOut.Checked) { '' } else { $txtOutDir.Text.Trim() }
            $batchMap = @{}
            $entries = @(foreach ($item in $pendingItems) {
                $outPath = Resolve-IUKItemOutputPath -InputPath $item.InputPath -OutputDir $outDir `
                    -Engine 'comfyui' -ExistingPolicy $opts.ExistingOutput -UsedPaths $state.UsedOutputPaths
                $item.Engine = 'comfyui'
                $item.OutputPath = $outPath
                $item.ErrorMessage = ''
                $item.Status = '待处理'
                $batchMap[$item.Id] = $item
                @{ id = $item.Id; input = $item.InputPath; output = $outPath }
            })

            $manifestPath = Join-Path ([IO.Path]::GetTempPath()) ("iuk-comfy-batch-" + [guid]::NewGuid().ToString('N') + ".json")
            $state.CurrentBatchManifestPath = $manifestPath
            $manifestJson = ConvertTo-Json -InputObject $entries -Depth 3 -Compress
            [IO.File]::WriteAllText($manifestPath, $manifestJson, [Text.UTF8Encoding]::new($false))
            $argsList = @(Build-IUKComfyBatchArguments -UpscaleScriptPath (Join-Path $Root 'Upscale.ps1') `
                -ManifestPath $manifestPath -Options $opts -ContinueOnError:($cmbFail.SelectedIndex -ne 1))

            $state.CurrentRunLog.Clear()
            $state.CurrentRunner = [ImageUpscaleKit.Execution.IukAsyncProcessRunner]::new('pwsh.exe', $argsList, $Root)
            $state.CurrentBatchItems = $batchMap
            $state.CurrentItem = $next
            $pollTimer.Start()
            & $refreshQueueUI
            return
        }

        $invocation = & $getQueueInvocation $next $opts $state.UsedOutputPaths
        $next.Engine = $opts.Engine
        $next.OutputPath = $invocation.OutputPath
        $state.CurrentRunLog.Clear()
        $state.CurrentRunner = [ImageUpscaleKit.Execution.IukAsyncProcessRunner]::new('pwsh.exe', $invocation.Arguments, $Root)
    } catch {
        $startError = $_.Exception.GetBaseException().Message
        if ($state.CurrentBatchManifestPath) {
            if ($state.CurrentRunner) {
                $state.CurrentRunner.Dispose()
                $state.CurrentRunner = $null
            }
            & $cleanupBatchManifest
        }
        $next.Status = '失败'
        $next.ErrorMessage = $startError
        $state.IsRunning = $false
        $state.CurrentItem = $null
        $pollTimer.Stop()
        & $showStatusLog "无法启动 - $($next.FileName)" $next.ErrorMessage -IsError
        & $refreshQueueUI
        & $saveQueueStateSafe
        return
    }
    $next.Status = '处理中'
    $next.ErrorMessage = ''
    $state.CurrentItem = $next
    & $saveQueueStateSafe
    & $showStatusLog "运行中 - $($next.FileName)" "引擎: $($opts.Engine)`r`n输入: $($next.InputPath)`r`n输出: $($next.OutputPath)"
    & $refreshQueueUI
    $pollTimer.Start()
}

$drainBatchOutput = {
    param($Runner)
    foreach ($line in $Runner.DrainOutput()) {
        [void]$state.CurrentRunLog.Add($line)
        if ($line -match '^\[IUK-ITEM-START\] (?<id>[^|]+)$') {
            $batchItem = $state.CurrentBatchItems[$Matches.id]
            if ($batchItem) {
                $batchItem.Status = '处理中'
                $state.CurrentItem = $batchItem
                & $saveQueueStateSafe
                & $showStatusLog "运行中 - $($batchItem.FileName)" "引擎: comfyui`r`n输入: $($batchItem.InputPath)`r`n输出: $($batchItem.OutputPath)"
                & $refreshQueueUI
            }
            continue
        }

        if ($line -notmatch '^\[IUK-ITEM-(?<status>OK|FAIL)\] (?<id>[^|]+)\|(?<elapsed>\d+(?:\.\d+)?)\|(?<detail>.*)$') { continue }
        $batchItem = $state.CurrentBatchItems[$Matches.id]
        if (-not $batchItem) { continue }
        $elapsed = [double]$Matches.elapsed
        $batchItem.ElapsedMs = $elapsed
        if ($Matches.status -eq 'OK') {
            $batchItem.Status = '已完成'
            $batchItem.OutputPath = $Matches.detail
            $state.LastResultPath = $batchItem.OutputPath
            $state.LastOutputDir = Split-Path -Parent $batchItem.OutputPath
            $resObj = [ImageUpscaleKit.UI.ComparatorResultItem]@{
                Id = [guid]::NewGuid().ToString('N')
                Label = '{0} ({1:F1}s)' -f $batchItem.Engine, ($elapsed / 1000.0)
                Engine = $batchItem.Engine
                FilePath = $batchItem.OutputPath
                ElapsedMs = $elapsed
            }
            [void]$batchItem.Results.Add($resObj)
            $previewError = if ($queueList.SelectedIndices.Count -eq 0 -or $state.Queue[$queueList.SelectedIndices[0]].Id -eq $batchItem.Id) {
                & $loadQueueItemToComparator $batchItem
            }
            & $showStatusLog "已完成 - $($batchItem.FileName)" ("输出: {0}`r`n耗时: {1:F2}s" -f $batchItem.OutputPath, ($elapsed / 1000.0)) -PreviewError $previewError
        } else {
            $batchItem.Status = '失败'
            $batchItem.ErrorMessage = $Matches.detail
            & $showStatusLog "失败 - $($batchItem.FileName)" $batchItem.ErrorMessage -IsError
        }
        & $saveQueueStateSafe
        & $refreshQueueUI
    }
}

$pollTimer.Add_Tick({
    $runner = $state.CurrentRunner
    $item = $state.CurrentItem
    if (-not $runner -or -not $item) {
        $pollTimer.Stop()
        return
    }
    if ($state.CurrentBatchItems) {
        & $drainBatchOutput $runner
        if (-not $runner.HasExited) { return }
        & $drainBatchOutput $runner
        $exitCode = $runner.ExitCode
        $wasKilled = $runner.WasKilled
        $runner.Dispose()
        $state.CurrentRunner = $null

        $unfinished = @($state.CurrentBatchItems.Values | Where-Object { $_.Status -in '待处理', '处理中' })
        if ($wasKilled) {
            $state.StopRequested = $true
            foreach ($batchItem in $unfinished) {
                $batchItem.Status = '已取消'
                $batchItem.ErrorMessage = '用户中止'
            }
            & $showStatusLog '已取消 - ComfyUI' '用户中止了当前批次。'
        } else {
            if ($unfinished.Count -gt 0) {
                $errorMessage = ($state.CurrentRunLog | Select-Object -Last 10) -join "`r`n"
                if ([string]::IsNullOrWhiteSpace($errorMessage)) { $errorMessage = "退出码: $exitCode" }
                foreach ($batchItem in $unfinished) {
                    $batchItem.Status = '失败'
                    $batchItem.ErrorMessage = $errorMessage
                }
                & $showStatusLog '失败 - ComfyUI' $errorMessage -IsError
            }
            if (($exitCode -ne 0 -or $unfinished.Count -gt 0) -and $cmbFail.SelectedIndex -eq 1) {
                $state.StopRequested = $true
            }
        }

        & $cleanupBatchManifest
        $state.CurrentItem = $null
        & $saveQueueStateSafe
        & $refreshQueueUI
        & $startNextPending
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
    & $saveQueueStateSafe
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
        if ($q.Status -eq '待处理' -and (-not $state.CurrentBatchItems -or -not $state.CurrentBatchItems.ContainsKey($q.Id))) {
            $q.Status = '已取消'
        }
    }
    & $refreshQueueUI
    & $saveQueueStateSafe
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
    & $cleanupBatchManifest
    $pollTimer.Dispose()
})
