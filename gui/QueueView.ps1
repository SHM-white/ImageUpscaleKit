$queueStatePath = Join-Path $Root 'temp\gui-queue-state.json'
$saveQueueStateSafe = {
    if ($state.SuppressQueueSave) { return }
    try { Save-IUKQueueState -Queue $state.Queue -StatePath $queueStatePath } catch {}
}

# --- Left Pane: Queue + Status/Error Details ---
$leftToolbar = [System.Windows.Forms.FlowLayoutPanel]::new()
$leftToolbar.Dock = [System.Windows.Forms.DockStyle]::Top
$leftToolbar.Height = 65
$leftToolbar.AutoSize = $true
$leftToolbar.Padding = [System.Windows.Forms.Padding]::new(4, 3, 4, 2)

$btnRemoveSel = [System.Windows.Forms.Button]::new(); $btnRemoveSel.Text = '移除选中'; $btnRemoveSel.Size = [System.Drawing.Size]::new(76, 24)
$btnClearDone = [System.Windows.Forms.Button]::new(); $btnClearDone.Text = '清已完成'; $btnClearDone.Size = [System.Drawing.Size]::new(76, 24)
$btnRetryFail = [System.Windows.Forms.Button]::new(); $btnRetryFail.Text = '重试失败'; $btnRetryFail.Size = [System.Drawing.Size]::new(76, 24)
$btnRequeueAll = [System.Windows.Forms.Button]::new(); $btnRequeueAll.Text = '全部重新排队'; $btnRequeueAll.Size = [System.Drawing.Size]::new(110, 24)
$btnExportReport = [System.Windows.Forms.Button]::new(); $btnExportReport.Text = '导出报告'; $btnExportReport.Size = [System.Drawing.Size]::new(64, 24)
$leftToolbar.Controls.AddRange(@($btnRemoveSel, $btnClearDone, $btnRetryFail, $btnRequeueAll, $btnExportReport))
$leftToolbar.SetFlowBreak($btnClearDone, $true)

$queueList = [System.Windows.Forms.ListView]::new()
$queueList.Dock = [System.Windows.Forms.DockStyle]::Fill
$queueList.View = [System.Windows.Forms.View]::Details
$queueList.FullRowSelect = $true
$queueList.MultiSelect = $true
$queueList.GridLines = $true
$queueList.HideSelection = $false
$queueList.AllowDrop = $true
[void]$queueList.Columns.Add('文件', 124)
[void]$queueList.Columns.Add('状态', 62)
[void]$queueList.Columns.Add('耗时', 50)
[void]$queueList.Columns.Add('结果', 36)

$errPanel = [System.Windows.Forms.Panel]::new()
$errPanel.Dock = [System.Windows.Forms.DockStyle]::Bottom
$errPanel.Height = 136
$errPanel.Padding = [System.Windows.Forms.Padding]::new(4, 3, 4, 3)
$errPanel.BackColor = [System.Drawing.Color]::FromArgb(245, 247, 250)

$errHeader = [System.Windows.Forms.Panel]::new()
$errHeader.Dock = [System.Windows.Forms.DockStyle]::Top
$errHeader.Height = 24

$lblErrTitle = [System.Windows.Forms.Label]::new()
$lblErrTitle.Text = '运行状态 / 错误详情'
$lblErrTitle.Dock = [System.Windows.Forms.DockStyle]::Fill
$lblErrTitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$lblErrTitle.Font = [System.Drawing.Font]::new('Segoe UI', 8.5, [System.Drawing.FontStyle]::Bold)
$lblErrTitle.ForeColor = [System.Drawing.Color]::FromArgb(40, 48, 60)

$btnCopyErr = [System.Windows.Forms.Button]::new()
$btnCopyErr.Text = '复制'
$btnCopyErr.Dock = [System.Windows.Forms.DockStyle]::Right
$btnCopyErr.Width = 48

$txtErrLog = [System.Windows.Forms.TextBox]::new()
$txtErrLog.Dock = [System.Windows.Forms.DockStyle]::Fill
$txtErrLog.Multiline = $true
$txtErrLog.ReadOnly = $true
$txtErrLog.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$txtErrLog.WordWrap = $true
$txtErrLog.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 254)
$txtErrLog.ForeColor = [System.Drawing.Color]::FromArgb(30, 36, 44)
$txtErrLog.Text = '就绪：队列执行日志与失败原因将显示在此处。'

$errHeader.Controls.Add($lblErrTitle)
$errHeader.Controls.Add($btnCopyErr)
$errPanel.Controls.Add($txtErrLog)
$errPanel.Controls.Add($errHeader)

$lblDropHint = [System.Windows.Forms.Label]::new()
$lblDropHint.Text = '拖入图片/文件夹，或点击顶部「导入图片」'
$lblDropHint.Dock = [System.Windows.Forms.DockStyle]::Bottom
$lblDropHint.Height = 32
$lblDropHint.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$lblDropHint.ForeColor = [System.Drawing.Color]::DimGray
$lblDropHint.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 252)

$queueCtx = [System.Windows.Forms.ContextMenuStrip]::new()
$miOpenSrcDir = $queueCtx.Items.Add('打开原图目录')
$miOpenResFile = $queueCtx.Items.Add('打开最新结果图')
$miOpenResDir = $queueCtx.Items.Add('打开结果目录')
$miShowErr = $queueCtx.Items.Add('查看错误详情')
$miRequeue = $queueCtx.Items.Add('重新排队')
$miRequeueAll = $queueCtx.Items.Add('全部重新排队')
$miRemove = $queueCtx.Items.Add('从列表移除')
$queueList.ContextMenuStrip = $queueCtx

$outerSplit.Panel1.Controls.Add($queueList)
$outerSplit.Panel1.Controls.Add($leftToolbar)
$outerSplit.Panel1.Controls.Add($errPanel)
$outerSplit.Panel1.Controls.Add($lblDropHint)

$showStatusLog = {
    param([string]$Title, [string]$Body, [switch]$IsError, [string]$PreviewError)
    $lblErrTitle.Text = if ($Title) { $Title } else { '运行状态 / 错误详情' }
    $txtErrLog.Text = if ($PreviewError) {
        (@($Body, $PreviewError) | Where-Object { $_ }) -join "`r`n`r`n"
    } else {
        $Body
    }
    if ($IsError -or $PreviewError) {
        $lblErrTitle.ForeColor = [System.Drawing.Color]::Firebrick
        $txtErrLog.BackColor = [System.Drawing.Color]::FromArgb(255, 242, 242)
        $txtErrLog.ForeColor = [System.Drawing.Color]::DarkRed
    } else {
        $lblErrTitle.ForeColor = [System.Drawing.Color]::FromArgb(40, 48, 60)
        $txtErrLog.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 254)
        $txtErrLog.ForeColor = [System.Drawing.Color]::FromArgb(30, 36, 44)
    }
}

$btnExportReport.Add_Click({
    $dlg = [System.Windows.Forms.SaveFileDialog]::new()
    $dlg.Filter = 'CSV 报表 (*.csv)|*.csv|JSON 报表 (*.json)|*.json'
    $dlg.FileName = 'queue-report.csv'
    try {
        if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
            $report = Export-IUKQueueReport -Queue $state.Queue -OutputPath $dlg.FileName
            & $showStatusLog '已导出报告' "已导出 $($report.RowCount) 项到 $($report.OutputPath)"
        }
    } catch {
        & $showStatusLog '报告导出失败' $_.Exception.GetBaseException().Message -IsError
    } finally {
        $dlg.Dispose()
    }
})

$refreshQueueUI = {
    $state.Syncing = $true
    try {
        $topRow = if ($queueList.IsHandleCreated -and $queueList.Items.Count -gt 0) { $queueList.TopItem }
        $topId = $topRow.Tag.Id
        $topIndex = $topRow.Index
        $selectedIds = @{}
        foreach ($row in $queueList.SelectedItems) {
            $selectedIds[$row.Tag.Id] = $true
        }

        $queueList.BeginUpdate()
        try {
            $queueList.Items.Clear()
            for ($i = 0; $i -lt $state.Queue.Count; $i++) {
                $q = $state.Queue[$i]
                if ($q.Id -eq $topId) { $topIndex = $i }
                $lvi = [System.Windows.Forms.ListViewItem]::new($q.FileName)
                $lvi.Tag = $q
                $timeStr = if ($q.ElapsedMs -gt 0) { '{0:F1}s' -f ($q.ElapsedMs / 1000.0) } else { '-' }
                [void]$lvi.SubItems.Add($q.Status)
                [void]$lvi.SubItems.Add($timeStr)
                [void]$lvi.SubItems.Add([string]$q.Results.Count)
                switch ($q.Status) {
                    '已完成' { $lvi.ForeColor = [System.Drawing.Color]::DarkGreen }
                    '失败' { $lvi.ForeColor = [System.Drawing.Color]::Firebrick }
                    '处理中' { $lvi.ForeColor = [System.Drawing.Color]::RoyalBlue }
                    '已取消' { $lvi.ForeColor = [System.Drawing.Color]::Gray }
                }
                [void]$queueList.Items.Add($lvi)
                if ($selectedIds.ContainsKey($q.Id)) {
                    $lvi.Selected = $true
                }
            }
        } finally {
            $queueList.EndUpdate()
        }
        # Restore the viewport after WinForms inserts the rebuilt rows.
        if ($topRow -and $queueList.Items.Count -gt 0) {
            $queueList.TopItem = $queueList.Items[[Math]::Min($topIndex, $queueList.Items.Count - 1)]
        }

        $lblDropHint.Visible = ($state.Queue.Count -eq 0)
        $sum = Get-IUKQueueSummary $state.Queue
        $doneCount = $sum.Completed + $sum.Failed + $sum.Cancelled
        $progress.Maximum = [Math]::Max(1, $sum.Total)
        $progress.Value = [Math]::Min($progress.Maximum, $doneCount)
        $curText = if ($state.CurrentItem) { "当前: $($state.CurrentItem.FileName)" } elseif ($state.IsRunning) { '运行中' } else { '就绪' }
        $lblSummary.Text = "已完成: $($sum.Completed) | 失败: $($sum.Failed) | 待处理: $($sum.Pending) | $curText"
        $lblSummary.ForeColor = if ($sum.Failed -gt 0) { [System.Drawing.Color]::Firebrick } else { [System.Drawing.SystemColors]::ControlText }
        $btnCancelPending.Enabled = ($sum.Pending -gt 0)
        $btnAbort.Enabled = $state.IsRunning
        $btnStart.Enabled = (-not $state.IsRunning -and $sum.Pending -gt 0)
        $btnPreviewCommand.Enabled = (-not $state.IsRunning -and $sum.Total -gt 0)
    } finally {
        $state.Syncing = $false
    }
}

$loadQueueItemToComparator = {
    param($Item)
    if (-not $Item) { return }
    $previewErrors = [System.Collections.Generic.List[string]]::new()
    try {
        $compWrap.Control.LoadOriginal($Item.InputPath)
    } catch {
        $compWrap.Control.ClearAll()
        $previewErrors.Add("原图预览失败：$($Item.InputPath)`r`n$($_.Exception.GetBaseException().Message)")
    }
    $typedList = [System.Collections.Generic.List[ImageUpscaleKit.UI.ComparatorResultItem]]::new()
    foreach ($r in $Item.Results) {
        if ($r -is [ImageUpscaleKit.UI.ComparatorResultItem]) {
            [void]$typedList.Add($r)
        } else {
            [void]$typedList.Add([ImageUpscaleKit.UI.ComparatorResultItem]@{
                Id = [string]$r.Id
                Label = [string]$r.Label
                Engine = [string]$r.Engine
                Model = [string]$r.Model
                FilePath = [string]$r.FilePath
                ElapsedMs = [double]($r.ElapsedMs ?? 0)
            })
        }
    }
    $selIdx = if ($typedList.Count -gt 0) { $typedList.Count - 1 } else { -1 }
    try {
        $compWrap.Control.SetResults($typedList, $selIdx)
        $compWrap.Control.FitToWindow()
    } catch {
        $compWrap.Control.ClearAll()
        $resultPath = if ($selIdx -ge 0) { $typedList[$selIdx].FilePath }
        $previewErrors.Add("结果预览失败：$resultPath`r`n$($_.Exception.GetBaseException().Message)")
    }
    if ($previewErrors.Count -gt 0) { return ($previewErrors -join "`r`n`r`n") }
}

$enqueuePaths = {
    param([string[]]$Paths)
    $files = @(Expand-IUKDroppedPaths $Paths)
    if ($files.Count -eq 0) { return 0 }
    $existingSet = @{}
    foreach ($q in $state.Queue) { $existingSet[$q.InputPath] = $true }
    $added = 0
    $firstNewIdx = -1
    foreach ($f in $files) {
        if (-not $existingSet.ContainsKey($f)) {
            $item = New-IUKQueueItem -InputPath $f -Engine $cmbEngine.Text -PresetLabel $cmbPreset.Text
            [void]$state.Queue.Add($item)
            if ($firstNewIdx -lt 0) { $firstNewIdx = $state.Queue.Count - 1 }
            $added++
        }
    }
    & $refreshQueueUI
    if ($firstNewIdx -ge 0 -and $queueList.SelectedIndices.Count -eq 0) {
        $queueList.Items[$firstNewIdx].Selected = $true
    }
    & $saveQueueStateSafe
    return $added
}

$dragEnterHandler = {
    param($sender, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    } else {
        $e.Effect = [System.Windows.Forms.DragDropEffects]::None
    }
}
$dragDropHandler = {
    param($sender, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $dropped = [string[]]$e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
        & $enqueuePaths $dropped | Out-Null
    }
}

foreach ($dropCtrl in @($form, $queueList, $compWrap.Panel, $compWrap.Control)) {
    $dropCtrl.Add_DragEnter($dragEnterHandler)
    $dropCtrl.Add_DragDrop($dragDropHandler)
}

$btnImportFiles.Add_Click({
    $picked = Select-IUKImagesDialog $form $txtOutDir.Text
    if ($picked.Count -gt 0) { & $enqueuePaths $picked | Out-Null }
})

$btnImportDir.Add_Click({
    $dir = Select-IUKFolderDialog $form $txtOutDir.Text
    if ($dir) { & $enqueuePaths @($dir) | Out-Null }
})

$btnClearQueue.Add_Click({
    if ($state.IsRunning) { return }
    $state.Queue.Clear()
    $compWrap.Control.ClearAll()
    & $refreshQueueUI
    & $saveQueueStateSafe
})

$removeSelected = {
    foreach ($idx in @($queueList.SelectedIndices | Sort-Object -Descending)) {
        if ($state.Queue[$idx].Status -ne '处理中') { $state.Queue.RemoveAt($idx) }
    }
    & $refreshQueueUI
    & $saveQueueStateSafe
}
$btnRemoveSel.Add_Click($removeSelected)
$miRemove.Add_Click($removeSelected)

$btnClearDone.Add_Click({
    for ($i = $state.Queue.Count - 1; $i -ge 0; $i--) {
        if ($state.Queue[$i].Status -in @('已完成', '已取消')) {
            $state.Queue.RemoveAt($i)
        }
    }
    & $refreshQueueUI
    & $saveQueueStateSafe
})

$btnRetryFail.Add_Click({
    foreach ($q in $state.Queue) {
        if ($q.Status -in @('失败', '已取消')) {
            $q.Status = '待处理'
            $q.ErrorMessage = ''
        }
    }
    & $refreshQueueUI
    & $saveQueueStateSafe
})

$showQueueSelection = {
    if ($state.Syncing -or $queueList.SelectedIndices.Count -eq 0) { return }
    $idx = $queueList.SelectedIndices[0]
    if ($idx -ge 0 -and $idx -lt $state.Queue.Count) {
        $selItem = $state.Queue[$idx]
        $previewError = & $loadQueueItemToComparator $selItem
        if ($selItem.Status -eq '失败' -and $selItem.ErrorMessage) {
            & $showStatusLog "失败 - $($selItem.FileName)" $selItem.ErrorMessage -IsError -PreviewError $previewError
        } elseif ($selItem.Status -eq '已完成' -and $selItem.OutputPath) {
            & $showStatusLog "已完成 - $($selItem.FileName)" ("输出: {0}`r`n耗时: {1:F2}s" -f $selItem.OutputPath, ($selItem.ElapsedMs / 1000.0)) -PreviewError $previewError
        } elseif (-not $state.IsRunning -or $previewError) {
            & $showStatusLog "状态 - $($selItem.FileName)" ("当前状态: {0}`r`n输入: {1}" -f $selItem.Status, $selItem.InputPath) -PreviewError $previewError
        }
    }
}
$queueList.Add_SelectedIndexChanged($showQueueSelection)

$btnCopyErr.Add_Click({
    if (-not [string]::IsNullOrEmpty($txtErrLog.Text)) {
        [System.Windows.Forms.Clipboard]::SetText($txtErrLog.Text)
    }
})

$miShowErr.Add_Click({
    if ($queueList.SelectedIndices.Count -gt 0) {
        $q = $state.Queue[$queueList.SelectedIndices[0]]
        $detail = if ($q.ErrorMessage) { $q.ErrorMessage } elseif ($q.OutputPath) { "输出路径: $($q.OutputPath)" } else { "当前状态: $($q.Status)" }
        [System.Windows.Forms.MessageBox]::Show($form, $detail, "任务详情 - $($q.FileName)") | Out-Null
    }
})

$miOpenSrcDir.Add_Click({
    if ($queueList.SelectedIndices.Count -gt 0) {
        $q = $state.Queue[$queueList.SelectedIndices[0]]
        if (Test-Path -LiteralPath $q.InputPath) { Start-Process explorer.exe "/select,`"$($q.InputPath)`"" }
    }
})

$miOpenResFile.Add_Click({
    if ($queueList.SelectedIndices.Count -gt 0) {
        $q = $state.Queue[$queueList.SelectedIndices[0]]
        $resPath = if ($q.Results.Count -gt 0) { $q.Results[$q.Results.Count - 1].FilePath } else { $q.OutputPath }
        if ($resPath -and (Test-Path -LiteralPath $resPath)) { Start-Process $resPath }
    }
})

$miOpenResDir.Add_Click({
    if ($queueList.SelectedIndices.Count -gt 0) {
        $q = $state.Queue[$queueList.SelectedIndices[0]]
        $resPath = if ($q.Results.Count -gt 0) { $q.Results[$q.Results.Count - 1].FilePath } else { $q.OutputPath }
        if ($resPath -and (Test-Path -LiteralPath $resPath)) { Start-Process explorer.exe "/select,`"$resPath`"" }
    }
})

$requeueItems = {
    param($Items)
    foreach ($q in $Items) {
        if ($q.Status -eq '处理中') { continue }
        $q.Status = '待处理'
        $q.ErrorMessage = ''
    }
    & $refreshQueueUI
    if (-not $state.IsRunning) { & $showQueueSelection }
    & $saveQueueStateSafe
}

$miRequeue.Add_Click({
    & $requeueItems @($queueList.SelectedItems | ForEach-Object { $_.Tag })
})
$requeueAll = { & $requeueItems $state.Queue }
$btnRequeueAll.Add_Click($requeueAll)
$miRequeueAll.Add_Click($requeueAll)

$btnOpenResult.Add_Click({
    $target = $state.LastResultPath
    if ($queueList.SelectedIndices.Count -gt 0) {
        $q = $state.Queue[$queueList.SelectedIndices[0]]
        if ($q.Results.Count -gt 0) { $target = $q.Results[$q.Results.Count - 1].FilePath }
    }
    if ($target -and (Test-Path -LiteralPath $target)) { Start-Process $target }
    else { [System.Windows.Forms.MessageBox]::Show($form, '当前暂无可打开的结果图片。') | Out-Null }
})

$btnOpenOutDir.Add_Click({
    $dir = if ($txtOutDir.Text -and -not $chkAutoOut.Checked) { $txtOutDir.Text } elseif ($state.LastOutputDir) { $state.LastOutputDir } else { Join-Path $Root 'output' }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    Invoke-Item -LiteralPath $dir
})

$btnOpenLogs.Add_Click({
    $p = Join-Path $Root 'logs'
    New-Item -ItemType Directory -Force -Path $p | Out-Null
    Invoke-Item -LiteralPath $p
})
