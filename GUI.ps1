param(
    [switch]$TestMode
)

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

$guiModule = New-Module -ArgumentList @($Root, [bool]$TestMode) -ScriptBlock {
    param($Root, [bool]$TestMode)

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    . (Join-Path $Root 'ConfigHelpers.ps1')

    . (Join-Path $Root 'MagpieHelpers.ps1')
    . (Join-Path $Root 'ImageComparator.ps1')
    . (Join-Path $Root 'src\BatchQueue.ps1')

    Initialize-IUKComparatorTypes
    Initialize-IUKAsyncRunnerTypes

    $Script:IUKHasComfy = Test-Path -LiteralPath (Join-Path $Root 'ComfyUI.ps1') -PathType Leaf
    $Script:IUKHasRealCugan = Test-Path -LiteralPath (Join-Path $Root 'RealCUGAN.ps1') -PathType Leaf
    $Script:IUKHasModelManager = (Test-Path -LiteralPath (Join-Path $Root 'ModelManager.ps1') -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $Root 'gui\ModelManagerDialog.ps1') -PathType Leaf)

    # These scripts share the module scope for WinForms controls and callbacks.
    $guiDir = Join-Path $Root 'gui'
    . (Join-Path $guiDir 'ConfigBinding.ps1')
    . (Join-Path $guiDir 'PresetHelpers.ps1')

function Select-IUKImagesDialog([System.Windows.Forms.IWin32Window]$Owner, [string]$Initial = '') {
    $d = [System.Windows.Forms.OpenFileDialog]::new()
    $d.Filter = 'Images|*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff;*.webp|All files|*.*'
    $d.Multiselect = $true
    if ($Initial -and (Test-Path -LiteralPath $Initial)) {
        $d.InitialDirectory = if (Test-Path -LiteralPath $Initial -PathType Container) { $Initial } else { Split-Path -Parent $Initial }
    }
    try {
        if ($d.ShowDialog($Owner) -eq [System.Windows.Forms.DialogResult]::OK) { return @($d.FileNames) }
    } finally { $d.Dispose() }
    return @()
}

function Select-IUKFolderDialog([System.Windows.Forms.IWin32Window]$Owner, [string]$Initial = '') {
    $d = [System.Windows.Forms.FolderBrowserDialog]::new()
    $d.ShowNewFolderButton = $true
    if ($Initial -and (Test-Path -LiteralPath $Initial -PathType Container)) {
        $d.SelectedPath = [IO.Path]::GetFullPath($Initial)
    }
    try {
        if ($d.ShowDialog($Owner) -eq [System.Windows.Forms.DialogResult]::OK) { return $d.SelectedPath }
    } finally { $d.Dispose() }
    return $null
}

function Show-IUKTilePlannerDialog(
    [System.Windows.Forms.Form]$Owner,
    [string]$KitRoot,
    [string]$InitialEngine,
    [string]$InitialScale
) {
    $ErrorActionPreference = 'Stop'
    $plannerScript = Join-Path $KitRoot 'src\TilePlanner.ps1'
    if (-not (Test-Path -LiteralPath $plannerScript -PathType Leaf)) { throw '未找到 TilePlanner.ps1。' }
    . $plannerScript
    if (-not (Get-Command 'Get-IUKUpscalePlan' -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'TilePlanner.ps1 缺少分块估算功能。'
    }

    $dialog = [System.Windows.Forms.Form]::new()
    try {
        $dialog.Text = 'VRAM 分块估算'
        $dialog.ClientSize = [System.Drawing.Size]::new(360, 305)
        $dialog.FormBorderStyle = 'FixedDialog'
        $dialog.StartPosition = 'CenterParent'
        $dialog.MinimizeBox = $false
        $dialog.MaximizeBox = $false
        $dialog.ShowInTaskbar = $false
        $dialog.Font = $Owner.Font

        $grid = [System.Windows.Forms.TableLayoutPanel]::new()
        $grid.Dock = 'Fill'
        $grid.Padding = [System.Windows.Forms.Padding]::new(12)
        $grid.ColumnCount = 2
        $grid.RowCount = 7
        [void]$grid.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 48))
        [void]$grid.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 52))
        $dialog.Controls.Add($grid)

        $engineInput = [System.Windows.Forms.ComboBox]::new()
        $engineInput.DropDownStyle = 'DropDownList'
        $engineInput.Items.AddRange(@('ncnn', 'anime4kcpp', 'realcugan', 'comfyui'))
        $engineInput.SelectedItem = if ($engineInput.Items.Contains($InitialEngine)) { $InitialEngine } else { 'ncnn' }

        $widthInput = [System.Windows.Forms.NumericUpDown]::new()
        $heightInput = [System.Windows.Forms.NumericUpDown]::new()
        foreach ($dimensionInput in @($widthInput, $heightInput)) {
            $dimensionInput.Minimum = 1
            $dimensionInput.Maximum = 100000
        }
        $widthInput.Value = 1920
        $heightInput.Value = 1080

        $scaleInput = [System.Windows.Forms.ComboBox]::new()
        $scaleInput.DropDownStyle = 'DropDownList'
        $scaleInput.Items.AddRange(@('2', '3', '4'))
        $scaleInput.SelectedItem = if ($scaleInput.Items.Contains($InitialScale)) { $InitialScale } else { '2' }
        $vramInput = [System.Windows.Forms.NumericUpDown]::new()
        $vramInput.Minimum = 0.25
        $vramInput.Maximum = 1024
        $vramInput.DecimalPlaces = 2
        $vramInput.Increment = 0.25
        $vramInput.Value = 8

        $labels = @('处理引擎', '原图宽度（像素）', '原图高度（像素）', '放大倍率', '显存容量（GB）')
        $inputs = @($engineInput, $widthInput, $heightInput, $scaleInput, $vramInput)
        for ($row = 0; $row -lt $inputs.Count; $row++) {
            [void]$grid.RowStyles.Add([System.Windows.Forms.RowStyle]::new('AutoSize'))
            $label = [System.Windows.Forms.Label]::new()
            $label.Text = $labels[$row]
            $label.AutoSize = $true
            $label.Anchor = 'Left'
            $grid.Controls.Add($label, 0, $row)
            $inputs[$row].Dock = 'Fill'
            $grid.Controls.Add($inputs[$row], 1, $row)
        }

        $estimateButton = [System.Windows.Forms.Button]::new()
        $estimateButton.Text = '计算'
        $estimateButton.AutoSize = $true
        [void]$grid.RowStyles.Add([System.Windows.Forms.RowStyle]::new('AutoSize'))
        $grid.Controls.Add($estimateButton, 1, 5)
        $dialog.AcceptButton = $estimateButton

        $result = [System.Windows.Forms.TextBox]::new()
        $result.Multiline = $true
        $result.ReadOnly = $true
        $result.ScrollBars = 'Vertical'
        $result.Dock = 'Fill'
        [void]$grid.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
        $grid.Controls.Add($result, 0, 6)
        $grid.SetColumnSpan($result, 2)

        $updateEstimate = {
            try {
                $plan = Get-IUKUpscalePlan -Width ([int]$widthInput.Value) -Height ([int]$heightInput.Value) `
                    -Engine $engineInput.Text -Scale ([int]$scaleInput.Text) -VramGb ([double]$vramInput.Value)
                $tile = if ($plan.RecommendedTile -gt 0) { "$($plan.RecommendedTile) 像素" } else { '无需分块' }
                $overlap = if ($plan.RecommendedTile -gt 0) { '规划器未提供建议值' } else { '无需重叠' }
                $lines = @(
                    "建议分块大小：$tile"
                    "分块重叠：$overlap"
                    ('估算峰值显存：{0:N0} MB（预算 {1:N0} MB）' -f $plan.EstimatedPeakMb, $plan.VramBudgetMb)
                )
                if ($plan.Warning) { $lines += $plan.Warning }
                $result.Lines = $lines
            } catch {
                $result.Text = "无法完成估算。$($_.Exception.Message)"
            }
        }
        $estimateButton.Add_Click($updateEstimate)
        $dialog.Add_Shown($updateEstimate)
        [void]$dialog.ShowDialog($Owner)
    } finally {
        $dialog.Dispose()
    }
}

function Show-IUKLogAnalysisDialog([System.Windows.Forms.Form]$Owner, [string]$KitRoot) {
    $ErrorActionPreference = 'Stop'
    $analyzerScript = Join-Path $KitRoot 'src\LogAnalyzer.ps1'
    if (-not (Test-Path -LiteralPath $analyzerScript -PathType Leaf)) { throw '未找到 LogAnalyzer.ps1。' }
    . $analyzerScript
    if (-not (Get-Command 'Import-IUKRunLogEntries' -CommandType Function -ErrorAction SilentlyContinue) -or
        -not (Get-Command 'Get-IUKRunLogSummary' -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'LogAnalyzer.ps1 缺少日志导入或汇总功能。'
    }

    $logDir = Join-Path $KitRoot 'logs'
    $files = @(if (Test-Path -LiteralPath $logDir -PathType Container) {
        Get-ChildItem -LiteralPath $logDir -File -Recurse | Where-Object Extension -in '.csv', '.json'
    })
    if ($files.Count -eq 0) {
        [void][System.Windows.Forms.MessageBox]::Show($Owner, "未找到 CSV 或 JSON 运行日志。`r`n$logDir", '日志分析')
        return
    }

    $unreadable = [System.Collections.Generic.List[string]]::new()
    $entries = @(foreach ($file in $files) {
        try { Import-IUKRunLogEntries -Path $file.FullName }
        catch { $unreadable.Add($file.Name) }
    })
    $summary = Get-IUKRunLogSummary -Entries $entries
    $lines = @(
        "日志目录：$logDir"
        ('已读取 {0}/{1} 个文件，共 {2} 条记录' -f ($files.Count - $unreadable.Count), $files.Count, $summary.Total)
        ('成功 {0}    失败 {1}    跳过 {2}' -f $summary.Succeeded, $summary.Failed, $summary.Skipped)
        ('处理耗时：P50 {0:N0} ms    P95 {1:N0} ms' -f $summary.P50DurationMs, $summary.P95DurationMs)
        ''
        '主要失败类别'
    )
    $categories = @($summary.FailureTaxonomy.GetEnumerator() |
        Sort-Object -Property @{ Expression = 'Value'; Descending = $true }, Key |
        Select-Object -First 5)
    if ($categories.Count) {
        foreach ($category in $categories) { $lines += ('  {0}：{1}' -f $category.Key, $category.Value) }
    } else {
        $lines += '  无'
    }
    if ($unreadable.Count) {
        $lines += '', ('无法读取 {0} 个文件，例如 {1}。' -f $unreadable.Count, $unreadable[0])
    }
    [void][System.Windows.Forms.MessageBox]::Show($Owner, ($lines -join "`r`n"), '日志分析', 'OK', 'Information')
}

    $allCfg = Get-IUKConfig -Root $Root
    $cfg = Load-IUKGuiConfig $allCfg

    $form = [System.Windows.Forms.Form]::new()
    $form.Text = 'ImageUpscaleKit - 本地多引擎超分辨率与画质对比工具'
    $initW = [Math]::Max(1080, [int]$cfg.ui.window_width)
    $initH = [Math]::Max(680, [int]$cfg.ui.window_height)
    $form.Size = [System.Drawing.Size]::new($initW, $initH)
    $form.MinimumSize = [System.Drawing.Size]::new(1080, 680)
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.Font = [System.Drawing.Font]::new('Segoe UI', 9)
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::Sizable
    $form.MaximizeBox = $true
    $form.AllowDrop = $true

    $state = @{
        Config = $cfg
        Queue = [System.Collections.Generic.List[object]]::new()
        SuppressQueueSave = [bool]$TestMode
        IsRunning = $false
        CurrentRunner = $null
        CurrentItem = $null
        CurrentRunLog = [System.Collections.Generic.List[string]]::new()
        StopRequested = $false
        AdvancedExpanded = $false
        PluginPanels = @{}
        Presets = @()
        Syncing = $false
        UsedOutputPaths = @{}
        LastResultPath = ''
        LastOutputDir = ''
    }

    # --- Top Bar ---
    $topBar = [System.Windows.Forms.FlowLayoutPanel]::new()
    $topBar.Dock = [System.Windows.Forms.DockStyle]::Top
    $topBar.Height = 46
    $topBar.AutoSize = $true
    $topBar.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $topBar.WrapContents = $true
    $topBar.Padding = [System.Windows.Forms.Padding]::new(8, 6, 8, 6)
    $topBar.BackColor = [System.Drawing.Color]::FromArgb(245, 247, 250)

    function New-TopBtn([string]$Text, [int]$W = 86) {
        $b = [System.Windows.Forms.Button]::new()
        $b.Text = $Text
        $b.Size = [System.Drawing.Size]::new($W, 30)
        $b.Margin = [System.Windows.Forms.Padding]::new(2, 2, 4, 2)
        return $b
    }

    $btnImportFiles = New-TopBtn '导入图片' 84
    $btnImportDir = New-TopBtn '导入文件夹' 92
    $btnClearQueue = New-TopBtn '清空列表' 80

    $lblEngine = [System.Windows.Forms.Label]::new()
    $lblEngine.Text = '处理引擎:'
    $lblEngine.AutoSize = $true
    $lblEngine.Margin = [System.Windows.Forms.Padding]::new(10, 8, 3, 2)

    $cmbEngine = [System.Windows.Forms.ComboBox]::new()
    $cmbEngine.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbEngine.Width = 128
    $cmbEngine.Margin = [System.Windows.Forms.Padding]::new(2, 5, 8, 2)
    $engines = [System.Collections.Generic.List[string]]::new()
    foreach ($e in @('anime4kcpp', 'ncnn', 'magpie')) { [void]$engines.Add($e) }
    if ($Script:IUKHasRealCugan) { [void]$engines.Add('realcugan') }
    if ($Script:IUKHasComfy) { [void]$engines.Add('comfyui') }
    $cmbEngine.Items.AddRange($engines.ToArray())
    if ($cmbEngine.Items.Contains([string]$cfg.engine)) { $cmbEngine.SelectedItem = [string]$cfg.engine }
    else { $cmbEngine.SelectedIndex = 0 }

    $lblPreset = [System.Windows.Forms.Label]::new()
    $lblPreset.Text = '快捷方案:'
    $lblPreset.AutoSize = $true
    $lblPreset.Margin = [System.Windows.Forms.Padding]::new(4, 8, 3, 2)

    $cmbPreset = [System.Windows.Forms.ComboBox]::new()
    $cmbPreset.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbPreset.Width = 235
    $cmbPreset.Margin = [System.Windows.Forms.Padding]::new(2, 5, 8, 2)

    $btnApplyPreset = New-TopBtn '应用方案' 78
    $btnStart = New-TopBtn '开始处理' 106
    $btnStart.BackColor = [System.Drawing.Color]::FromArgb(30, 120, 215)
    $btnStart.ForeColor = [System.Drawing.Color]::White
    $btnStart.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnStart.Font = [System.Drawing.Font]::new('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)

    $btnSetup = New-TopBtn '安装/修复后端' 110
    $btnModelMgr = New-TopBtn '权重/模型管理' 112
    $btnModelMgr.Visible = $Script:IUKHasModelManager
    $btnTilePlanner = New-TopBtn 'VRAM 分块估算' 116
    $btnLogAnalyzer = New-TopBtn '日志分析' 80

    $topBar.Controls.AddRange(@(
        $btnImportFiles, $btnImportDir, $btnClearQueue,
        $lblEngine, $cmbEngine,
        $lblPreset, $cmbPreset, $btnApplyPreset,
        $btnStart, $btnSetup, $btnModelMgr, $btnTilePlanner, $btnLogAnalyzer
    ))

    # --- Bottom Bar (TableLayoutPanel prevents off-screen overflow at any window width/DPI) ---
    $bottomBar = [System.Windows.Forms.Panel]::new()
    $bottomBar.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $bottomBar.Height = 90
    $bottomBar.Padding = [System.Windows.Forms.Padding]::new(10, 4, 10, 4)
    $bottomBar.BackColor = [System.Drawing.Color]::FromArgb(245, 247, 250)

    $bottomGrid = [System.Windows.Forms.TableLayoutPanel]::new()
    $bottomGrid.Dock = [System.Windows.Forms.DockStyle]::Fill
    $bottomGrid.ColumnCount = 2
    $bottomGrid.RowCount = 2
    [void]$bottomGrid.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 46))
    [void]$bottomGrid.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 54))
    [void]$bottomGrid.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 26))
    [void]$bottomGrid.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))

    $progress = [System.Windows.Forms.ProgressBar]::new()
    $progress.Dock = [System.Windows.Forms.DockStyle]::Fill
    $progress.Margin = [System.Windows.Forms.Padding]::new(0, 3, 10, 3)

    $lblSummary = [System.Windows.Forms.Label]::new()
    $lblSummary.Dock = [System.Windows.Forms.DockStyle]::Fill
    $lblSummary.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $lblSummary.AutoEllipsis = $true
    $lblSummary.Text = '已完成: 0 | 失败: 0 | 待处理: 0 | 就绪'

    $lblBackendStatus = [System.Windows.Forms.Label]::new()
    $lblBackendStatus.Dock = [System.Windows.Forms.DockStyle]::Fill
    $lblBackendStatus.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $lblBackendStatus.AutoEllipsis = $true
    $lblBackendStatus.Margin = [System.Windows.Forms.Padding]::new(0, 2, 10, 0)

    $bottomBtnPanel = [System.Windows.Forms.FlowLayoutPanel]::new()
    $bottomBtnPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $bottomBtnPanel.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $bottomBtnPanel.WrapContents = $false
    $bottomBtnPanel.Padding = [System.Windows.Forms.Padding]::new(0, 8, 0, 0)

    function New-BottomBtn([string]$Text, [int]$W = 94) {
        $b = [System.Windows.Forms.Button]::new()
        $b.Text = $Text
        $b.Size = [System.Drawing.Size]::new($W, 30)
        $b.Margin = [System.Windows.Forms.Padding]::new(4, 2, 0, 2)
        return $b
    }

    $btnOpenLogs = New-BottomBtn '打开日志' 86
    $btnOpenOutDir = New-BottomBtn '打开输出目录' 106
    $btnOpenResult = New-BottomBtn '打开结果图' 96
    $btnAbort = New-BottomBtn '中止当前' 86
    $btnCancelPending = New-BottomBtn '取消待处理' 96
    $btnAbort.Enabled = $false
    $btnCancelPending.Enabled = $false

    $bottomBtnPanel.Controls.AddRange(@($btnOpenLogs, $btnOpenOutDir, $btnOpenResult, $btnAbort, $btnCancelPending))
    $bottomGrid.Controls.Add($progress, 0, 0)
    $bottomGrid.Controls.Add($lblSummary, 1, 0)
    $bottomGrid.Controls.Add($lblBackendStatus, 0, 1)
    $bottomGrid.Controls.Add($bottomBtnPanel, 1, 1)
    $bottomBar.Controls.Add($bottomGrid)

    # --- Main Split Containers (Left Queue | Center Comparator | Right Config) ---
    $outerSplit = [System.Windows.Forms.SplitContainer]::new()
    $outerSplit.Dock = [System.Windows.Forms.DockStyle]::Fill
    $outerSplit.Orientation = [System.Windows.Forms.Orientation]::Vertical
    $outerSplit.Size = [System.Drawing.Size]::new($initW - 20, $initH - 166)
    $outerSplit.FixedPanel = [System.Windows.Forms.FixedPanel]::Panel1
    $outerSplit.Panel1MinSize = 220
    $outerSplit.Panel2MinSize = 660
    $outerSplit.SplitterDistance = 280

    $innerSplit = [System.Windows.Forms.SplitContainer]::new()
    $innerSplit.Dock = [System.Windows.Forms.DockStyle]::Fill
    $innerSplit.Orientation = [System.Windows.Forms.Orientation]::Vertical
    $innerSplit.Size = [System.Drawing.Size]::new($initW - 305, $initH - 166)
    $innerSplit.FixedPanel = [System.Windows.Forms.FixedPanel]::Panel2
    $innerSplit.Panel1MinSize = 320
    $innerSplit.Panel2MinSize = 350
    $innerSplit.SplitterDistance = [Math]::Max(320, ($initW - 305) - 368)

    $outerSplit.Panel2.Controls.Add($innerSplit)

    # --- Center Pane: Image Comparator ---
    $compWrap = New-IUKComparatorPanel -ShowFileButtons
    $compWrap.Control.AllowDrop = $true
    $compWrap.Panel.AllowDrop = $true
    $innerSplit.Panel1.Controls.Add($compWrap.Panel)

    # --- Right Pane: Engine Parameters + Output + Collapsible Advanced ---
    $cardW = 334
    $rightScroll = [System.Windows.Forms.Panel]::new()
    $rightScroll.Dock = [System.Windows.Forms.DockStyle]::Fill
    $rightScroll.AutoScroll = $true
    $rightScroll.Padding = [System.Windows.Forms.Padding]::new(6)
    $innerSplit.Panel2.Controls.Add($rightScroll)

    $rightStack = [System.Windows.Forms.FlowLayoutPanel]::new()
    $rightStack.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $rightStack.WrapContents = $false
    $rightStack.AutoSize = $true
    $rightStack.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $rightStack.Width = $cardW + 8
    $rightScroll.Controls.Add($rightStack)

    # Output group
    $grpOut = [System.Windows.Forms.GroupBox]::new()
    $grpOut.Text = '输出与队列策略'
    $grpOut.Size = [System.Drawing.Size]::new($cardW, 152)
    $rightStack.Controls.Add($grpOut)

    $chkAutoOut = [System.Windows.Forms.CheckBox]::new()
    $chkAutoOut.Text = '自动输出到原图所在目录'
    $chkAutoOut.Location = [System.Drawing.Point]::new(10, 22)
    $chkAutoOut.AutoSize = $true
    $chkAutoOut.Checked = [bool]$cfg.ui.auto_output

    $txtOutDir = [System.Windows.Forms.TextBox]::new()
    $txtOutDir.Location = [System.Drawing.Point]::new(10, 48)
    $txtOutDir.Size = [System.Drawing.Size]::new(242, 24)
    $txtOutDir.Text = Get-IUKGuiOutputDirectory $allCfg

    $btnBrowseOut = [System.Windows.Forms.Button]::new()
    $btnBrowseOut.Text = '选目录'
    $btnBrowseOut.Location = [System.Drawing.Point]::new(258, 46)
    $btnBrowseOut.Size = [System.Drawing.Size]::new(66, 26)

    $lblExist = [System.Windows.Forms.Label]::new(); $lblExist.Text = '已有文件:'; $lblExist.Location = [System.Drawing.Point]::new(10, 84); $lblExist.Size = [System.Drawing.Size]::new(76, 22)
    $cmbExist = [System.Windows.Forms.ComboBox]::new(); $cmbExist.DropDownStyle = 'DropDownList'; $cmbExist.Location = [System.Drawing.Point]::new(90, 80); $cmbExist.Size = [System.Drawing.Size]::new(234, 24)
    $cmbExist.Items.AddRange(@('自动加序号 (_1, _2)', '覆盖已有文件', '停止并提示错误'))
    $existKeys = @('rename', 'overwrite', 'error')
    $ei = [Array]::IndexOf($existKeys, [string]$cfg.anime4kcpp.existing_output)
    $cmbExist.SelectedIndex = if ($ei -ge 0) { $ei } else { 0 }

    $lblFail = [System.Windows.Forms.Label]::new(); $lblFail.Text = '单张失败:'; $lblFail.Location = [System.Drawing.Point]::new(10, 116); $lblFail.Size = [System.Drawing.Size]::new(76, 22)
    $cmbFail = [System.Windows.Forms.ComboBox]::new(); $cmbFail.DropDownStyle = 'DropDownList'; $cmbFail.Location = [System.Drawing.Point]::new(90, 112); $cmbFail.Size = [System.Drawing.Size]::new(234, 24)
    $cmbFail.Items.AddRange(@('继续处理下一张', '立即停止队列'))
    $cmbFail.SelectedIndex = if ([string]$cfg.ui.fail_policy -eq 'stop') { 1 } else { 0 }

    $grpOut.Controls.AddRange(@($chkAutoOut, $txtOutDir, $btnBrowseOut, $lblExist, $cmbExist, $lblFail, $cmbFail))

    # Anime4KCPP basic group
    $grpAcBasic = [System.Windows.Forms.GroupBox]::new()
    $grpAcBasic.Text = 'Anime4KCPP / ACNet (2x PNG)'
    $grpAcBasic.Size = [System.Drawing.Size]::new($cardW, 98)
    $rightStack.Controls.Add($grpAcBasic)

    $lblAcM = [System.Windows.Forms.Label]::new(); $lblAcM.Text = '模型:'; $lblAcM.Location = [System.Drawing.Point]::new(10, 26); $lblAcM.Size = [System.Drawing.Size]::new(48, 22)
    $cmbAcModel = [System.Windows.Forms.ComboBox]::new(); $cmbAcModel.DropDownStyle = 'DropDownList'; $cmbAcModel.Location = [System.Drawing.Point]::new(62, 22); $cmbAcModel.Size = [System.Drawing.Size]::new(196, 24)
    $btnAcRefresh = [System.Windows.Forms.Button]::new(); $btnAcRefresh.Text = '刷新'; $btnAcRefresh.Location = [System.Drawing.Point]::new(264, 21); $btnAcRefresh.Size = [System.Drawing.Size]::new(60, 26)
    $lblAcNote = [System.Windows.Forms.Label]::new(); $lblAcNote.Text = '直接放大 2 倍输出 PNG（支持中文路径）'; $lblAcNote.Location = [System.Drawing.Point]::new(10, 58); $lblAcNote.Size = [System.Drawing.Size]::new(314, 28); $lblAcNote.ForeColor = [System.Drawing.Color]::DimGray
    $grpAcBasic.Controls.AddRange(@($lblAcM, $cmbAcModel, $btnAcRefresh, $lblAcNote))

    # NCNN basic group
    $grpNcnnBasic = [System.Windows.Forms.GroupBox]::new()
    $grpNcnnBasic.Text = 'Real-ESRGAN / NCNN Vulkan'
    $grpNcnnBasic.Size = [System.Drawing.Size]::new($cardW, 102)
    $rightStack.Controls.Add($grpNcnnBasic)

    $lblNM = [System.Windows.Forms.Label]::new(); $lblNM.Text = '模型:'; $lblNM.Location = [System.Drawing.Point]::new(10, 26); $lblNM.Size = [System.Drawing.Size]::new(48, 22)
    $cmbNcnnModel = [System.Windows.Forms.ComboBox]::new(); $cmbNcnnModel.DropDownStyle = 'DropDownList'; $cmbNcnnModel.Location = [System.Drawing.Point]::new(62, 22); $cmbNcnnModel.Size = [System.Drawing.Size]::new(196, 24)
    $btnNcnnRefresh = [System.Windows.Forms.Button]::new(); $btnNcnnRefresh.Text = '刷新'; $btnNcnnRefresh.Location = [System.Drawing.Point]::new(264, 21); $btnNcnnRefresh.Size = [System.Drawing.Size]::new(60, 26)
    $lblNS = [System.Windows.Forms.Label]::new(); $lblNS.Text = '倍率:'; $lblNS.Location = [System.Drawing.Point]::new(10, 62); $lblNS.Size = [System.Drawing.Size]::new(48, 22)
    $cmbNcnnScale = [System.Windows.Forms.ComboBox]::new(); $cmbNcnnScale.DropDownStyle = 'DropDownList'; $cmbNcnnScale.Items.AddRange(@('auto', '2', '3', '4')); $cmbNcnnScale.Location = [System.Drawing.Point]::new(62, 58); $cmbNcnnScale.Size = [System.Drawing.Size]::new(100, 24)
    $grpNcnnBasic.Controls.AddRange(@($lblNM, $cmbNcnnModel, $btnNcnnRefresh, $lblNS, $cmbNcnnScale))

    # Magpie basic group
    $grpMagpieBasic = [System.Windows.Forms.GroupBox]::new()
    $grpMagpieBasic.Text = 'MagpieFX / HLSL'
    $grpMagpieBasic.Size = [System.Drawing.Size]::new($cardW, 214)
    $rightStack.Controls.Add($grpMagpieBasic)

    $lblMST = [System.Windows.Forms.Label]::new(); $lblMST.Text = '方式:'; $lblMST.Location = [System.Drawing.Point]::new(10, 24); $lblMST.Size = [System.Drawing.Size]::new(48, 22)
    $cmbMagType = [System.Windows.Forms.ComboBox]::new(); $cmbMagType.DropDownStyle = 'DropDownList'; $cmbMagType.Items.AddRange(@('mode', 'family', 'effect')); $cmbMagType.Location = [System.Drawing.Point]::new(62, 20); $cmbMagType.Size = [System.Drawing.Size]::new(136, 24)
    $btnMagRefresh = [System.Windows.Forms.Button]::new(); $btnMagRefresh.Text = '刷新'; $btnMagRefresh.Location = [System.Drawing.Point]::new(206, 19); $btnMagRefresh.Size = [System.Drawing.Size]::new(118, 26)
    $lblMM = [System.Windows.Forms.Label]::new(); $lblMM.Text = '方案:'; $lblMM.Location = [System.Drawing.Point]::new(10, 56); $lblMM.Size = [System.Drawing.Size]::new(48, 22)
    $cmbMagMode = [System.Windows.Forms.ComboBox]::new(); $cmbMagMode.DropDownStyle = 'DropDownList'; $cmbMagMode.Location = [System.Drawing.Point]::new(62, 52); $cmbMagMode.Size = [System.Drawing.Size]::new(262, 24)
    $lblMT = [System.Windows.Forms.Label]::new(); $lblMT.Text = '档位:'; $lblMT.Location = [System.Drawing.Point]::new(10, 88); $lblMT.Size = [System.Drawing.Size]::new(48, 22)
    $cmbMagTier = [System.Windows.Forms.ComboBox]::new(); $cmbMagTier.DropDownStyle = 'DropDownList'; $cmbMagTier.Location = [System.Drawing.Point]::new(62, 84); $cmbMagTier.Size = [System.Drawing.Size]::new(262, 24)
    $lblMagScale = [System.Windows.Forms.Label]::new(); $lblMagScale.Text = '目标倍率:'; $lblMagScale.Location = [System.Drawing.Point]::new(10, 120); $lblMagScale.AutoSize = $true
    $cmbMagScale = [System.Windows.Forms.ComboBox]::new(); $cmbMagScale.DropDownStyle = 'DropDownList'; $cmbMagScale.Items.AddRange(@('auto', '2', '3', '4')); $cmbMagScale.Location = [System.Drawing.Point]::new(72, 116); $cmbMagScale.Size = [System.Drawing.Size]::new(100, 24)
    $txtMagPreview = [System.Windows.Forms.TextBox]::new(); $txtMagPreview.Location = [System.Drawing.Point]::new(10, 148); $txtMagPreview.Size = [System.Drawing.Size]::new(314, 56); $txtMagPreview.Multiline = $true; $txtMagPreview.ReadOnly = $true; $txtMagPreview.ScrollBars = 'Vertical'
    $grpMagpieBasic.Controls.AddRange(@($lblMST, $cmbMagType, $btnMagRefresh, $lblMM, $cmbMagMode, $lblMT, $cmbMagTier, $lblMagScale, $cmbMagScale, $txtMagPreview))

    # Dynamic plugin panel slot (gui\*Panel.ps1 from PR 3 / PR 5)
    $pluginHost = [System.Windows.Forms.Panel]::new()
    $pluginHost.AutoSize = $true
    $pluginHost.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $pluginHost.Width = $cardW
    $pluginHost.MinimumSize = [System.Drawing.Size]::new($cardW, 0)
    $rightStack.Controls.Add($pluginHost)

    $guiPluginDir = Join-Path $Root 'gui'
    if (Test-Path -LiteralPath $guiPluginDir -PathType Container) {
        $mmDialogScript = Join-Path $guiPluginDir 'ModelManagerDialog.ps1'
        if (Test-Path -LiteralPath $mmDialogScript -PathType Leaf) {
            try { . $mmDialogScript } catch {}
        }
        foreach ($ps in Get-ChildItem -LiteralPath $guiPluginDir -Filter '*Panel.ps1' -File | Sort-Object Name) {
            try {
                . $ps.FullName
            } catch {}
        }
        if ((Get-Command 'New-IUKComfyUIPanel' -ErrorAction SilentlyContinue) -and $Script:IUKHasComfy) {
            try {
                $cp = New-IUKComfyUIPanel -Root $Root
                $cp.Panel.Width = $cardW
                $cp.Panel.Visible = $false
                $pluginHost.Controls.Add($cp.Panel)
                $state.PluginPanels['comfyui'] = $cp
            } catch {}
        }
        if ((Get-Command 'New-IUKRealCUGANPanel' -ErrorAction SilentlyContinue) -and $Script:IUKHasRealCugan) {
            try {
                $rp = New-IUKRealCUGANPanel -Root $Root
                $rp.Panel.Width = $cardW
                $rp.Panel.Visible = $false
                $pluginHost.Controls.Add($rp.Panel)
                $state.PluginPanels['realcugan'] = $rp
            } catch {}
        }
    }

    $state.Presets = @(Get-IUKQuickPresets $Root)
    foreach ($preset in $state.Presets) { [void]$cmbPreset.Items.Add($preset.Label) }
    if ($cmbPreset.Items.Count -gt 0) { $cmbPreset.SelectedIndex = 0 }

    # Collapsible Advanced Toggle & Group (Collapsed by default)
    $btnAdvToggle = [System.Windows.Forms.Button]::new()
    $btnAdvToggle.Text = '▶ 高级参数（默认折叠）'
    $btnAdvToggle.Size = [System.Drawing.Size]::new($cardW, 28)
    $btnAdvToggle.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $rightStack.Controls.Add($btnAdvToggle)

    $grpAdv = [System.Windows.Forms.GroupBox]::new()
    $grpAdv.Text = '高级选项'
    $grpAdv.Size = [System.Drawing.Size]::new($cardW, 232)
    $grpAdv.Visible = $false
    $rightStack.Controls.Add($grpAdv)

    $lblAcP = [System.Windows.Forms.Label]::new(); $lblAcP.Text = 'AC 处理器:'; $lblAcP.Location = [System.Drawing.Point]::new(10, 24); $lblAcP.Size = [System.Drawing.Size]::new(82, 22)
    $cmbAcProc = [System.Windows.Forms.ComboBox]::new(); $cmbAcProc.DropDownStyle = 'DropDownList'; $cmbAcProc.Items.AddRange(@('auto', 'cuda', 'opencl', 'cpu')); $cmbAcProc.Location = [System.Drawing.Point]::new(96, 20); $cmbAcProc.Size = [System.Drawing.Size]::new(108, 24)
    $lblAcDev = [System.Windows.Forms.Label]::new(); $lblAcDev.Text = '设备:'; $lblAcDev.Location = [System.Drawing.Point]::new(212, 24); $lblAcDev.Size = [System.Drawing.Size]::new(44, 22)
    $numAcDev = [System.Windows.Forms.NumericUpDown]::new(); $numAcDev.Location = [System.Drawing.Point]::new(260, 20); $numAcDev.Width = 64; $numAcDev.Maximum = 65535
    $lblAcBatch = [System.Windows.Forms.Label]::new(); $lblAcBatch.Text = 'AC 批大小:'; $lblAcBatch.Location = [System.Drawing.Point]::new(10, 56); $lblAcBatch.Size = [System.Drawing.Size]::new(82, 22)
    $numAcBatch = [System.Windows.Forms.NumericUpDown]::new(); $numAcBatch.Location = [System.Drawing.Point]::new(96, 52); $numAcBatch.Width = 76; $numAcBatch.Minimum = 1; $numAcBatch.Maximum = 256

    $lblNT = [System.Windows.Forms.Label]::new(); $lblNT.Text = 'NCNN Tile:'; $lblNT.Location = [System.Drawing.Point]::new(10, 90); $lblNT.Size = [System.Drawing.Size]::new(82, 22)
    $txtNcnnTile = [System.Windows.Forms.TextBox]::new(); $txtNcnnTile.Location = [System.Drawing.Point]::new(96, 86); $txtNcnnTile.Size = [System.Drawing.Size]::new(76, 24)
    $lblNG = [System.Windows.Forms.Label]::new(); $lblNG.Text = 'GPU:'; $lblNG.Location = [System.Drawing.Point]::new(186, 90); $lblNG.Size = [System.Drawing.Size]::new(40, 22)
    $txtNcnnGpu = [System.Windows.Forms.TextBox]::new(); $txtNcnnGpu.Location = [System.Drawing.Point]::new(230, 86); $txtNcnnGpu.Size = [System.Drawing.Size]::new(94, 24)
    $lblNJ = [System.Windows.Forms.Label]::new(); $lblNJ.Text = '线程:'; $lblNJ.Location = [System.Drawing.Point]::new(10, 122); $lblNJ.Size = [System.Drawing.Size]::new(82, 22)
    $txtNcnnThreads = [System.Windows.Forms.TextBox]::new(); $txtNcnnThreads.Location = [System.Drawing.Point]::new(96, 118); $txtNcnnThreads.Size = [System.Drawing.Size]::new(120, 24)
    $chkNcnnTta = [System.Windows.Forms.CheckBox]::new(); $chkNcnnTta.Text = 'TTA'; $chkNcnnTta.Location = [System.Drawing.Point]::new(230, 120); $chkNcnnTta.AutoSize = $true

    $lblMRaw = [System.Windows.Forms.Label]::new(); $lblMRaw.Text = 'HLSL 文件:'; $lblMRaw.Location = [System.Drawing.Point]::new(10, 156); $lblMRaw.Size = [System.Drawing.Size]::new(82, 22)
    $cmbMagRaw = [System.Windows.Forms.ComboBox]::new(); $cmbMagRaw.DropDownStyle = 'DropDownList'; $cmbMagRaw.Location = [System.Drawing.Point]::new(96, 152); $cmbMagRaw.Size = [System.Drawing.Size]::new(228, 24)
    $btnOpenMagCfg = [System.Windows.Forms.Button]::new(); $btnOpenMagCfg.Text = 'Magpie 配置'; $btnOpenMagCfg.Location = [System.Drawing.Point]::new(10, 188); $btnOpenMagCfg.Size = [System.Drawing.Size]::new(152, 28)
    $btnOpenHlslDir = [System.Windows.Forms.Button]::new(); $btnOpenHlslDir.Text = 'HLSL 目录'; $btnOpenHlslDir.Location = [System.Drawing.Point]::new(172, 188); $btnOpenHlslDir.Size = [System.Drawing.Size]::new(152, 28)

    $grpAdv.Controls.AddRange(@(
        $lblAcP, $cmbAcProc, $lblAcDev, $numAcDev, $lblAcBatch, $numAcBatch,
        $lblNT, $txtNcnnTile, $lblNG, $txtNcnnGpu, $lblNJ, $txtNcnnThreads, $chkNcnnTta,
        $lblMRaw, $cmbMagRaw, $btnOpenMagCfg, $btnOpenHlslDir
    ))

    $btnSaveCfg = [System.Windows.Forms.Button]::new()
    $btnSaveCfg.Text = '保存设置'
    $btnSaveCfg.Size = [System.Drawing.Size]::new($cardW, 30)
    $rightStack.Controls.Add($btnSaveCfg)

    $btnPreviewCommand = [System.Windows.Forms.Button]::new()
    $btnPreviewCommand.Text = '预览离线命令'
    $btnPreviewCommand.Size = [System.Drawing.Size]::new($cardW, 30)
    $rightStack.Controls.Add($btnPreviewCommand)

    . (Join-Path $guiDir 'BackendStatus.ps1')
    . (Join-Path $guiDir 'QueueView.ps1')
    . (Join-Path $guiDir 'QueueRunner.ps1')
    $form.Add_FormClosing({ & $saveQueueStateSafe })

    # Assemble Form in WinForms reverse-Z docking order
    $form.Controls.Add($outerSplit)
    $form.Controls.Add($topBar)
    $form.Controls.Add($bottomBar)

    $updateEnginePanels = {
        $eng = $cmbEngine.Text
        $grpAcBasic.Visible = ($eng -eq 'anime4kcpp')
        $grpNcnnBasic.Visible = ($eng -eq 'ncnn')
        $grpMagpieBasic.Visible = ($eng -eq 'magpie')
        foreach ($key in $state.PluginPanels.Keys) {
            $state.PluginPanels[$key].Panel.Visible = ($eng -eq $key)
        }
        $txtOutDir.Enabled = -not $chkAutoOut.Checked
        $btnBrowseOut.Enabled = -not $chkAutoOut.Checked
    }

    # Initialize field values
    & $refreshAcModels
    & $refreshNcnnModels
    $cmbAcProc.SelectedItem = [string]$cfg.anime4kcpp.processor
    if ($cmbAcProc.SelectedIndex -lt 0) { $cmbAcProc.SelectedItem = 'auto' }
    $numAcDev.Value = [Math]::Clamp([int]$cfg.anime4kcpp.device, 0, 65535)
    $numAcBatch.Value = [Math]::Clamp([int]$cfg.anime4kcpp.batch_size, 1, 256)
    $cmbNcnnScale.SelectedItem = [string]$cfg.ncnn.scale
    if ($cmbNcnnScale.SelectedIndex -lt 0) { $cmbNcnnScale.SelectedItem = 'auto' }
    $txtNcnnTile.Text = [string]$cfg.ncnn.tile
    $txtNcnnGpu.Text = [string]$cfg.ncnn.gpu
    $txtNcnnThreads.Text = [string]$cfg.ncnn.threads
    $chkNcnnTta.Checked = [bool]$cfg.ncnn.tta
    $cmbMagType.SelectedItem = [string]$cfg.magpie.selection_type
    if ($cmbMagType.SelectedIndex -lt 0) { $cmbMagType.SelectedItem = 'mode' }
    $magpieScale = [string]($cfg.magpie.target_scale ?? 'auto')
    if ($magpieScale -and -not $cmbMagScale.Items.Contains($magpieScale)) {
        [void]$cmbMagScale.Items.Add($magpieScale)
    }
    $cmbMagScale.SelectedItem = if ($magpieScale) { $magpieScale } else { 'auto' }
    & $refreshMagpie
    & $refreshBackendStatus
    & $updateEnginePanels
    if (-not $TestMode -and (Test-Path -LiteralPath $queueStatePath -PathType Leaf)) {
        $state.SuppressQueueSave = $true
        try {
            $restored = Restore-IUKQueueState -StatePath $queueStatePath
            foreach ($it in $restored.Items) { [void]$state.Queue.Add($it) }
            if ($restored.RecoveredCount -gt 0) {
                & $showStatusLog '已恢复上次队列' "已恢复上次中断的队列（$($restored.RecoveredCount) 项已重置为待处理，跳过 $($restored.SkippedMissingCount) 项缺失文件）。"
            }
        } catch {} finally {
            $state.SuppressQueueSave = $false
        }
    }
    & $refreshQueueUI

    $cmbEngine.Add_SelectedIndexChanged({ & $updateEnginePanels })
    $btnApplyPreset.Add_Click($applyPreset)
    $btnTilePlanner.Add_Click({
        try {
            $initialScale = if ($cmbEngine.Text -eq 'ncnn') { $cmbNcnnScale.Text } else { '2' }
            Show-IUKTilePlannerDialog $form $Root $cmbEngine.Text $initialScale
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, 'VRAM 分块估算', 'OK', 'Warning')
        }
    })
    $btnLogAnalyzer.Add_Click({
        try { Show-IUKLogAnalysisDialog $form $Root }
        catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '日志分析', 'OK', 'Warning')
        }
    })
    $chkAutoOut.Add_CheckedChanged({ & $updateEnginePanels })
    $btnBrowseOut.Add_Click({
        $d = Select-IUKFolderDialog $form $txtOutDir.Text
        if ($d) { $txtOutDir.Text = $d; $chkAutoOut.Checked = $false; & $updateEnginePanels }
    })

    $btnAcRefresh.Add_Click({ & $refreshAcModels; & $refreshBackendStatus })
    $btnNcnnRefresh.Add_Click({ & $refreshNcnnModels; & $refreshBackendStatus })
    $btnMagRefresh.Add_Click({ $state.Config = Load-IUKGuiConfig; & $refreshMagpie; & $refreshBackendStatus })
    $cmbMagType.Add_SelectedIndexChanged({ & $refreshMagpie })
    $cmbMagMode.Add_SelectedIndexChanged({ & $refreshMagpieTiers; & $updateMagpiePreview })
    $cmbMagTier.Add_SelectedIndexChanged({ & $updateMagpiePreview })
    $cmbMagRaw.Add_SelectedIndexChanged({ & $updateMagpiePreview })

    $btnOpenMagCfg.Add_Click({
        $cf = & $magConfigFile; $mf = & $modeFile
        if (Test-Path -LiteralPath $cf) { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $cf) }
        elseif (Test-Path -LiteralPath $mf) { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $mf) }
        else { [System.Windows.Forms.MessageBox]::Show($form, '未找到 Magpie 配置文件。') | Out-Null }
    })

    $btnOpenHlslDir.Add_Click({
        $ed = & $effectsDir
        if (Test-Path -LiteralPath $ed) { Invoke-Item -LiteralPath $ed }
        else { [System.Windows.Forms.MessageBox]::Show($form, '请先安装 Magpie 后端。') | Out-Null }
    })

    $btnAdvToggle.Add_Click({
        $state.AdvancedExpanded = -not $state.AdvancedExpanded
        $grpAdv.Visible = $state.AdvancedExpanded
        $btnAdvToggle.Text = if ($state.AdvancedExpanded) { '▼ 高级参数' } else { '▶ 高级参数（默认折叠）' }
    })

    $btnSaveCfg.Add_Click({
        if (& $saveCurrentConfig) {
            [System.Windows.Forms.MessageBox]::Show($form, '设置已保存。') | Out-Null
        }
    })

    $btnModelMgr.Add_Click({
        if (-not (Get-Command 'Show-IUKModelManagerDialog' -ErrorAction SilentlyContinue)) {
            [System.Windows.Forms.MessageBox]::Show($form, '未找到 ModelManagerDialog 模块，请确保已安装 PR #5 权重管理脚本。') | Out-Null
            return
        }
        $comfyDir = ''
        if ($state.PluginPanels.ContainsKey('comfyui') -and $state.PluginPanels['comfyui'].Context.TxtDir) {
            $comfyDir = [string]$state.PluginPanels['comfyui'].Context.TxtDir.Text.Trim()
        }
        Show-IUKModelManagerDialog -Root $Root -ComfyInstallDir $comfyDir -OwnerForm $form
        & $refreshAcModels; & $refreshNcnnModels; & $refreshBackendStatus
        if ($state.PluginPanels.ContainsKey('comfyui') -and $state.PluginPanels['comfyui'].RefreshModels) {
            try { & $state.PluginPanels['comfyui'].RefreshModels } catch {}
        }
    })

    $mainWin = [pscustomobject]@{
        Form = $form
        State = $state
        Controls = @{
            TopBar = $topBar
            BottomBar = $bottomBar
            OuterSplit = $outerSplit
            InnerSplit = $innerSplit
            QueueList = $queueList
            Comparator = $compWrap
            EngineCombo = $cmbEngine
            PresetCombo = $cmbPreset
            AdvancedButton = $btnAdvToggle
            AdvancedGroup = $grpAdv
            FailPolicyCombo = $cmbFail
            AutoOutputCheck = $chkAutoOut
            OutputDirText = $txtOutDir
            SummaryLabel = $lblSummary
            ProgressBar = $progress
            ErrorLogText = $txtErrLog
            BottomBarTable = $bottomGrid
            BottomButtonPanel = $bottomBtnPanel
            ModelManagerButton = $btnModelMgr
            TilePlannerButton = $btnTilePlanner
            LogAnalyzerButton = $btnLogAnalyzer
            PreviewCommandButton = $btnPreviewCommand
            ExportReportButton = $btnExportReport
        }
        Actions = @{
            EnqueuePaths = $enqueuePaths
            ApplyPreset = $applyPreset
            RefreshQueue = $refreshQueueUI
            LoadItemToComparator = $loadQueueItemToComparator
            CancelPending = $cancelPendingAction
            AbortCurrent = $abortCurrentAction
            SaveConfig = $saveCurrentConfig
            ShowStatusLog = $showStatusLog
        }
    }

    function Get-IUKMainWindowResult { return $mainWin }
    Export-ModuleMember -Function Get-IUKMainWindowResult
}

$mainWin = & $guiModule { Get-IUKMainWindowResult }
if ($TestMode) {
    return $mainWin
}
try {
    [void]$mainWin.Form.ShowDialog()
} finally {
    $mainWin.Form.Dispose()
    Remove-Module $guiModule -Force -ErrorAction SilentlyContinue
}
