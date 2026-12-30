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

function Read-IUKPresetName([System.Windows.Forms.Form]$Owner) {
    $dialog = [System.Windows.Forms.Form]::new()
    try {
        $dialog.Text = '存为预设'
        $dialog.Font = $Owner.Font
        $dialog.StartPosition = 'CenterParent'
        $dialog.FormBorderStyle = 'FixedDialog'
        $dialog.MinimizeBox = $false
        $dialog.MaximizeBox = $false
        $dialog.ShowInTaskbar = $false
        $dialog.ClientSize = [System.Drawing.Size]::new(340, 112)

        $label = [System.Windows.Forms.Label]::new()
        $label.Text = '预设名称（英文字母、数字、下划线或连字符）'
        $label.AutoSize = $true
        $label.Location = [System.Drawing.Point]::new(12, 12)

        $nameBox = [System.Windows.Forms.TextBox]::new()
        $nameBox.Location = [System.Drawing.Point]::new(12, 38)
        $nameBox.Width = 316

        $save = [System.Windows.Forms.Button]::new()
        $save.Text = '保存'
        $save.Location = [System.Drawing.Point]::new(172, 74)
        $save.DialogResult = 'OK'
        $save.Enabled = $false
        $nameBox.Add_TextChanged({
            $save.Enabled = $nameBox.Text.Trim() -cmatch '\A[A-Za-z0-9_-]+\z'
        }.GetNewClosure())

        $cancel = [System.Windows.Forms.Button]::new()
        $cancel.Text = '取消'
        $cancel.Location = [System.Drawing.Point]::new(253, 74)
        $cancel.DialogResult = 'Cancel'
        $dialog.AcceptButton = $save
        $dialog.CancelButton = $cancel
        $dialog.Controls.AddRange(@($label, $nameBox, $save, $cancel))
        if ($dialog.ShowDialog($Owner) -eq 'OK') { return $nameBox.Text.Trim() }
    } finally {
        $dialog.Dispose()
    }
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

function Show-IUKPathToolDialog(
    [System.Windows.Forms.Form]$Owner,
    [string]$Title,
    [string[]]$PathLabels,
    [string]$FileFilter,
    [switch]$AllowFolders,
    [string]$ActionText,
    [string]$Instructions,
    [scriptblock]$RunTool,
    [string[]]$InitialPaths = @(),
    [switch]$FoldersOnly
) {
    $dialog = [System.Windows.Forms.Form]::new()
    try {
        $dialog.Text = $Title
        $dialog.StartPosition = 'CenterParent'
        $dialog.ClientSize = [System.Drawing.Size]::new(620, 340)
        $dialog.MinimumSize = [System.Drawing.Size]::new(540, 280)
        $dialog.MinimizeBox = $false
        $dialog.ShowInTaskbar = $false
        $dialog.Font = $Owner.Font

        $grid = [System.Windows.Forms.TableLayoutPanel]::new()
        $grid.Dock = 'Fill'
        $grid.Padding = [System.Windows.Forms.Padding]::new(12)
        $grid.ColumnCount = if ($AllowFolders -and -not $FoldersOnly) { 4 } else { 3 }
        $grid.RowCount = $PathLabels.Count + 2
        [void]$grid.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('AutoSize'))
        [void]$grid.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 100))
        for ($column = 2; $column -lt $grid.ColumnCount; $column++) {
            [void]$grid.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('AutoSize'))
        }
        $dialog.Controls.Add($grid)

        $selectFile = {
            param($sender)
            $inputBox = $sender.Tag
            $picker = [System.Windows.Forms.OpenFileDialog]::new()
            try {
                $picker.Filter = $FileFilter
                $picker.CheckFileExists = $true
                $picker.RestoreDirectory = $true
                if (Test-Path -LiteralPath $inputBox.Text -PathType Container) {
                    $picker.InitialDirectory = $inputBox.Text
                } elseif (Test-Path -LiteralPath $inputBox.Text -PathType Leaf) {
                    $picker.FileName = $inputBox.Text
                }
                if ($picker.ShowDialog($dialog) -eq 'OK') { $inputBox.Text = $picker.FileName }
            } finally {
                $picker.Dispose()
            }
        }
        $selectFolder = {
            param($sender)
            $inputBox = $sender.Tag
            $folder = Select-IUKFolderDialog $dialog $inputBox.Text
            if ($folder) { $inputBox.Text = $folder }
        }

        $pathInputs = @(for ($row = 0; $row -lt $PathLabels.Count; $row++) {
            [void]$grid.RowStyles.Add([System.Windows.Forms.RowStyle]::new('AutoSize'))
            $label = [System.Windows.Forms.Label]::new()
            $label.Text = $PathLabels[$row]
            $label.AutoSize = $true
            $label.Anchor = 'Left'
            $grid.Controls.Add($label, 0, $row)

            $inputBox = [System.Windows.Forms.TextBox]::new()
            $inputBox.Dock = 'Fill'
            if ($row -lt $InitialPaths.Count) { $inputBox.Text = $InitialPaths[$row] }
            $grid.Controls.Add($inputBox, 1, $row)

            if (-not $FoldersOnly) {
                $fileButton = [System.Windows.Forms.Button]::new()
                $fileButton.Text = '选文件…'
                $fileButton.AutoSize = $true
                $fileButton.Tag = $inputBox
                $fileButton.Add_Click($selectFile)
                $grid.Controls.Add($fileButton, 2, $row)
            }

            if ($AllowFolders -or $FoldersOnly) {
                $folderButton = [System.Windows.Forms.Button]::new()
                $folderButton.Text = '选文件夹…'
                $folderButton.AutoSize = $true
                $folderButton.Tag = $inputBox
                $folderButton.Add_Click($selectFolder)
                $grid.Controls.Add($folderButton, ($grid.ColumnCount - 1), $row)
            }
            $inputBox
        })

        $result = [System.Windows.Forms.TextBox]::new()
        $result.Multiline = $true
        $result.ReadOnly = $true
        $result.ScrollBars = 'Vertical'
        $result.Dock = 'Fill'
        $result.Text = $Instructions
        [void]$grid.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
        $grid.Controls.Add($result, 0, $PathLabels.Count)
        $grid.SetColumnSpan($result, $grid.ColumnCount)

        $runButton = [System.Windows.Forms.Button]::new()
        $runButton.Text = $ActionText
        $runButton.AutoSize = $true
        $runButton.Add_Click({
            $ErrorActionPreference = 'Stop'
            try {
                $paths = @(for ($i = 0; $i -lt $pathInputs.Count; $i++) {
                    $path = $pathInputs[$i].Text.Trim()
                    if (-not $path -or -not (Test-Path -LiteralPath $path)) {
                        throw "请选择有效的$($PathLabels[$i])路径。"
                    }
                    $item = Get-Item -LiteralPath $path
                    if ($item -isnot [System.IO.FileSystemInfo]) {
                        throw "请选择文件系统中的$($PathLabels[$i])路径。"
                    }
                    $item
                })
                $dialog.UseWaitCursor = $true
                $result.Text = '正在处理…'
                $result.Refresh()
                $result.Lines = @(& $RunTool $paths)
            } catch {
                $result.Text = $_.Exception.Message
            } finally {
                $dialog.UseWaitCursor = $false
            }
        })

        $closeButton = [System.Windows.Forms.Button]::new()
        $closeButton.Text = '关闭'
        $closeButton.AutoSize = $true
        $closeButton.DialogResult = 'Cancel'
        $actions = [System.Windows.Forms.FlowLayoutPanel]::new()
        $actions.AutoSize = $true
        $actions.Dock = 'Fill'
        $actions.FlowDirection = 'RightToLeft'
        $actions.Controls.AddRange(@($closeButton, $runButton))
        [void]$grid.RowStyles.Add([System.Windows.Forms.RowStyle]::new('AutoSize'))
        $grid.Controls.Add($actions, 0, ($PathLabels.Count + 1))
        $grid.SetColumnSpan($actions, $grid.ColumnCount)
        $dialog.AcceptButton = $runButton
        $dialog.CancelButton = $closeButton

        [void]$dialog.ShowDialog($Owner)
    } finally {
        $dialog.Dispose()
    }
}

function Show-IUKQualityDialog([System.Windows.Forms.Form]$Owner, [string]$KitRoot) {
    $ErrorActionPreference = 'Stop'
    $qualityScript = Join-Path $KitRoot 'src\QualityEvaluator.ps1'
    if (-not (Test-Path -LiteralPath $qualityScript -PathType Leaf)) { throw '未找到 QualityEvaluator.ps1。' }
    . $qualityScript

    Show-IUKPathToolDialog -Owner $Owner -Title '画质对比' -PathLabels @('参考图像', '放大图像') -AllowFolders `
        -FileFilter '图像文件|*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff;*.webp|所有文件|*.*' `
        -ActionText '开始对比' -Instructions '请选择两张图像，或选择两个文件夹以按文件名配对。' -RunTool {
            param([System.IO.FileSystemInfo[]]$Paths)
            $referencePath = $Paths[0].FullName
            $upscaledPath = $Paths[1].FullName
            $isFolderComparison = $Paths[0] -is [System.IO.DirectoryInfo]
            if ($isFolderComparison -ne ($Paths[1] -is [System.IO.DirectoryInfo])) {
                throw '请选择两个文件或两个文件夹。'
            }

            "参考图像：$referencePath"
            "放大图像：$upscaledPath"
            ''
            if ($isFolderComparison) {
                $evaluation = Invoke-IUKQualityEvaluation -ReferenceDir $referencePath -UpscaledDir $upscaledPath
                "配对 $($evaluation.PairCount) 组，低于阈值 $($evaluation.OutlierCount) 组，失败 $($evaluation.FailedCount) 组"
                "未配对：参考 $($evaluation.UnmatchedReference.Count) 张，放大 $($evaluation.UnmatchedUpscaled.Count) 张"
                if ($evaluation.PairCount -eq 0) {
                    '未找到可对比的图像配对。'
                    return
                }
                $psnrY = $evaluation.AvgPsnrY
                $psnrRgb = $evaluation.AvgPsnrRgb
                $ssimY = $evaluation.AvgSsimY
                '平均画质指标'
            } else {
                $pair = Measure-IUKImagePairQuality -ReferencePath $referencePath -UpscaledPath $upscaledPath
                if ($pair.Error) { throw $pair.Error }
                $psnrY = $pair.PsnrY
                $psnrRgb = $pair.PsnrRgb
                $ssimY = $pair.SsimY
            }
            "PSNR（亮度）：$(Format-IUKQualityNumber $psnrY '0.00') dB"
            "PSNR（RGB）：$(Format-IUKQualityNumber $psnrRgb '0.00') dB"
            "SSIM（亮度）：$(Format-IUKQualityNumber $ssimY '0.0000')"
        }
}

function Show-IUKManifestDialog([System.Windows.Forms.Form]$Owner, [string]$KitRoot) {
    $ErrorActionPreference = 'Stop'
    $manifestScript = Join-Path $KitRoot 'src\JobManifest.ps1'
    if (-not (Test-Path -LiteralPath $manifestScript -PathType Leaf)) { throw '未找到 JobManifest.ps1。' }
    . $manifestScript

    Show-IUKPathToolDialog -Owner $Owner -Title '任务清单' -PathLabels @('JSON 清单') `
        -FileFilter 'JSON 清单|*.json' -ActionText '验证并预览' `
        -Instructions '请选择 JSON 清单以查看验证结果和解析后的任务。' -RunTool {
            param([System.IO.FileSystemInfo[]]$Paths)
            if ($Paths[0] -isnot [System.IO.FileInfo]) { throw '请选择 JSON 清单文件。' }
            $manifestPath = $Paths[0].FullName
            $plan = Invoke-IUKJobManifestPlan -ManifestPath $manifestPath -DryRun
            if ($null -eq $plan) { throw '未返回任务预览。' }

            "清单：$manifestPath"
            if ($plan.Errors) {
                ''
                '验证错误'
                $plan.Errors
            }
            if ($plan.Warnings) {
                ''
                '警告'
                $plan.Warnings
            }
            $jobs = $plan.ResolvedJobs ?? $plan.Jobs ?? $plan.Plan.Jobs
            ''
            if ($null -eq $jobs) {
                '预览结果'
                ConvertTo-Json -InputObject $plan -Depth 32
                return
            }
            "已解析任务：$(@($jobs).Count)"
            $jobNumber = 0
            foreach ($job in $jobs) {
                $jobNumber++
                ''
                "任务 $jobNumber"
                ($job | Format-List -Property * | Out-String -Width 140).Trim()
            }
        }
}

function Show-IUKConfigValidationDialog([System.Windows.Forms.Form]$Owner, [string]$KitRoot) {
    $ErrorActionPreference = 'Stop'
    $validatorScript = Join-Path $KitRoot 'src\ConfigValidator.ps1'
    if (-not (Test-Path -LiteralPath $validatorScript -PathType Leaf)) { throw '未找到 ConfigValidator.ps1。' }
    . $validatorScript

    $kitConfigPath = [System.IO.Path]::GetFullPath((Join-Path $KitRoot 'config.json'))
    Show-IUKPathToolDialog -Owner $Owner -Title '配置检查' -PathLabels @('JSON 配置') `
        -FileFilter 'JSON 配置|*.json' -InitialPaths @($kitConfigPath) -ActionText '开始检查' `
        -Instructions '默认检查当前配置（含 config.local.json，如存在）。也可选择其他 JSON 配置文件。' -RunTool {
            param([System.IO.FileSystemInfo[]]$Paths)
            if ($Paths[0] -isnot [System.IO.FileInfo]) { throw '请选择 JSON 配置文件。' }
            $configPath = $Paths[0].FullName
            "配置文件：$configPath"
            try {
                if ($configPath -eq $kitConfigPath) {
                    $localConfigPath = Join-Path $KitRoot 'config.local.json'
                    if (Test-Path -LiteralPath $localConfigPath -PathType Leaf) {
                        "本地覆盖：$localConfigPath"
                    }
                    $cfg = Get-IUKConfig -Root $KitRoot
                } else {
                    $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable -NoEnumerate
                    if ($cfg -isnot [System.Collections.IDictionary]) { throw 'JSON 配置的根节点必须是对象。' }
                }
                $validation = Test-IUKConfigObject -Config $cfg -BaseDir $KitRoot -CheckFiles
            } catch {
                '检查结果：未通过'
                ''
                "错误：$($_.Exception.Message)"
                return
            }

            $status = if ($validation.Ok) { '通过' } else { '未通过' }
            "检查结果：$status（$($validation.Errors.Count) 个错误，$($validation.Warnings.Count) 个警告）"
            if ($validation.Errors.Count) {
                ''
                '验证错误'
                $validation.Errors
            }
            if ($validation.Warnings.Count) {
                ''
                '警告'
                $validation.Warnings
            }
        }
}

function Show-IUKBenchmarkDiffDialog([System.Windows.Forms.Form]$Owner, [string]$KitRoot) {
    $ErrorActionPreference = 'Stop'
    $benchmarkDiffScript = Join-Path $KitRoot 'src\BenchmarkDiff.ps1'
    if (-not (Test-Path -LiteralPath $benchmarkDiffScript -PathType Leaf)) { throw '未找到 BenchmarkDiff.ps1。' }
    . $benchmarkDiffScript

    Show-IUKPathToolDialog -Owner $Owner -Title '基准对比' -PathLabels @('基线 CSV', '当前 CSV') `
        -FileFilter '基准 CSV|*.csv' -ActionText '开始对比' `
        -Instructions '请选择基线和当前的基准 CSV 文件。' -RunTool {
            param([System.IO.FileSystemInfo[]]$Paths)
            foreach ($path in $Paths) {
                if ($path -isnot [System.IO.FileInfo] -or $path.Extension -ne '.csv') {
                    throw '请选择基准 CSV 文件。'
                }
            }

            $baselineRows = @(Import-IUKBenchmarkRows -Path $Paths[0].FullName)
            $candidateRows = @(Import-IUKBenchmarkRows -Path $Paths[1].FullName)
            $diff = Compare-IUKBenchmarkRuns -BaselineRows $baselineRows -CandidateRows $candidateRows
            (Format-IUKBenchmarkDiffMarkdown -Diff $diff) -split '\r?\n'
        }
}

function Show-IUKWatchPreviewDialog([System.Windows.Forms.Form]$Owner, [string]$KitRoot) {
    $ErrorActionPreference = 'Stop'
    $watchScript = Join-Path $KitRoot 'src\WatchFolder.ps1'
    if (-not (Test-Path -LiteralPath $watchScript -PathType Leaf)) { throw '未找到 WatchFolder.ps1。' }
    . $watchScript

    Show-IUKPathToolDialog -Owner $Owner -Title '监视预览' -PathLabels @('监视文件夹') -FoldersOnly `
        -ActionText '扫描预览' -Instructions '选择文件夹以预览当前目录中待处理的图像。扫描为只读。' -RunTool {
            param([System.IO.FileSystemInfo[]]$Paths)
            if ($Paths[0] -isnot [System.IO.DirectoryInfo]) { throw '请选择监视文件夹。' }
            $watchPath = $Paths[0].FullName
            $preview = Invoke-IUKWatchPass -WatchDir $watchPath -OutputDir $watchPath -DryRun -StabilityWaitMs 0 `
                -WarningAction SilentlyContinue -WarningVariable watchWarnings

            "监视文件夹：$watchPath"
            "待处理：$($preview.Processed.Count)    跳过：$($preview.Skipped.Count)    失败：$($preview.Failed.Count)"
            ''
            if ($preview.Processed.Count) {
                foreach ($entry in $preview.Processed) { [System.IO.Path]::GetFileName($entry.source) }
            } else {
                '当前没有待处理的图像。'
            }
            if ($watchWarnings) {
                ''
                '扫描警告'
                foreach ($warning in $watchWarnings) { $warning.Message }
            }
        }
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
    $btnExportManifest = New-TopBtn '导出队列清单' 106
    $btnImportManifest = New-TopBtn '导入队列清单' 106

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
    $btnSavePreset = New-TopBtn '存为预设' 78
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
    $btnQuality = New-TopBtn '画质对比' 80
    $btnManifest = New-TopBtn '任务清单' 80
    $btnExportPresets = New-TopBtn '预设导出' 80
    $btnConfigValidation = New-TopBtn '配置检查' 80
    $btnBenchmarkDiff = New-TopBtn '基准对比' 80
    $btnWatchPreview = New-TopBtn '监视预览' 80
    $btnTopOpenLogs = New-TopBtn '打开日志' 78
    $btnOpenOutput = New-TopBtn '打开输出' 78
    $btnOpenConfig = New-TopBtn '打开配置' 78

    $topBar.Controls.AddRange(@(
        $btnImportFiles, $btnImportDir, $btnClearQueue, $btnExportManifest, $btnImportManifest,
        $lblEngine, $cmbEngine,
        $lblPreset, $cmbPreset, $btnApplyPreset, $btnSavePreset,
        $btnStart, $btnSetup, $btnModelMgr, $btnTilePlanner,
        $btnLogAnalyzer, $btnQuality, $btnManifest, $btnExportPresets, $btnConfigValidation, $btnBenchmarkDiff, $btnWatchPreview, $btnTopOpenLogs, $btnOpenOutput, $btnOpenConfig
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

    $refreshPresets = {
        param([string]$SelectLabel)
        $state.Presets = @(Get-IUKQuickPresets $Root)
        $cmbPreset.Items.Clear()
        foreach ($preset in $state.Presets) { [void]$cmbPreset.Items.Add($preset.Label) }
        if ($cmbPreset.Items.Count -gt 0) {
            $cmbPreset.SelectedIndex = [Math]::Max(0, $cmbPreset.Items.IndexOf($SelectLabel))
        }
    }
    & $refreshPresets ''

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

    $capturePresetConfig = {
        $engine = $cmbEngine.Text
        $engineConfig = $state.Config.$engine
        $settings = switch ($engine) {
            'anime4kcpp' {
                @{
                    model = $cmbAcModel.Text
                    scale = 2
                    format = 'png'
                    processor = $cmbAcProc.Text
                    device = [int]$numAcDev.Value
                    batch_size = [int]$numAcBatch.Value
                    existing_output = $existKeys[$cmbExist.SelectedIndex]
                }
            }
            'ncnn' {
                @{
                    model = $cmbNcnnModel.Text
                    scale = $cmbNcnnScale.Text
                    tile = $txtNcnnTile.Text.Trim()
                    gpu = $txtNcnnGpu.Text.Trim()
                    threads = $txtNcnnThreads.Text.Trim()
                    tta = $chkNcnnTta.Checked
                }
            }
            'magpie' {
                @{
                    selection_type = $cmbMagType.Text
                    target_scale = $cmbMagScale.Text
                    mode = if ($cmbMagType.Text -eq 'mode') { $cmbMagMode.Text } else { '' }
                    family = if ($cmbMagType.Text -eq 'family') { $cmbMagMode.Text } else { '' }
                    tier = $cmbMagTier.Text
                    raw_effect = $cmbMagRaw.Text
                }
            }
            'realcugan' {
                $panel = $state.PluginPanels['realcugan'].Context
                if (-not $panel) { throw 'Real-CUGAN 设置面板不可用。' }
                $realCuganSettings = @{
                    model = $panel.CmbModel.Text
                    scale = $panel.CmbScale.Text
                    noise_level = $panel.CmbNoise.Text
                }
                if ($panel.TxtTile) { $realCuganSettings.tile = $panel.TxtTile.Text.Trim() }
                elseif ($null -ne $engineConfig.tile) { $realCuganSettings.tile = $engineConfig.tile }
                if ($panel.CmbFormat) { $realCuganSettings.format = $panel.CmbFormat.Text }
                $realCuganSettings
            }
            default { throw '当前引擎暂不支持保存为预设。' }
        }
        if (-not $settings.format -and $engineConfig.format) { $settings.format = $engineConfig.format }
        return @{ engine = $engine; $engine = $settings }
    }

    $cmbEngine.Add_SelectedIndexChanged({ & $updateEnginePanels })
    $btnApplyPreset.Add_Click($applyPreset)
    $btnSavePreset.Add_Click({
        try {
            $ErrorActionPreference = 'Stop'
            $presetName = Read-IUKPresetName $form
            if (-not $presetName) { return }
            $presetConfig = & $capturePresetConfig

            . (Join-Path $Root 'src\PresetProfiles.ps1')
            $storePath = Join-Path $Root 'presets.json'
            $presets = Get-IUKPresetStore -StorePath $storePath
            if ($presets.Keys -contains $presetName) {
                throw '该预设名称已存在，请使用其他名称。'
            }
            [void](Save-IUKPreset -StorePath $storePath -Name $presetName -Config $presetConfig)
            & $refreshPresets "[Preset] $presetName"
            [void][System.Windows.Forms.MessageBox]::Show($form, "已保存预设：$presetName", '存为预设', 'OK', 'Information')
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '存为预设', 'OK', 'Warning')
        }
    })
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
    $openLogsHandler = {
        try {
            $KitRoot = $Root
            $logDir = Join-Path $KitRoot 'logs' -ErrorAction Stop
            if (-not (Test-Path -LiteralPath $logDir -PathType Container -ErrorAction Stop)) {
                New-Item -ItemType Directory -Path $logDir -Force -ErrorAction Stop | Out-Null
            }
            Start-Process explorer.exe -ArgumentList @($logDir) -ErrorAction Stop
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, "无法打开日志目录。$($_.Exception.Message)", '打开日志', 'OK', 'Warning')
        }
    }
    $btnTopOpenLogs.Add_Click($openLogsHandler)
    $btnOpenLogs.Add_Click($openLogsHandler)
    $btnOpenOutput.Add_Click({
        try {
            $KitRoot = $Root
            $outDir = Join-Path $KitRoot 'output' -ErrorAction Stop
            $configuredOutDir = $txtOutDir.Text.Trim()
            if (-not $chkAutoOut.Checked -and $configuredOutDir) {
                try {
                    $configuredOutDir = [IO.Path]::GetFullPath($configuredOutDir, $KitRoot)
                } catch [System.ArgumentException], [System.NotSupportedException], [System.IO.IOException] {
                    $configuredOutDir = ''
                }
                if ([IO.Directory]::Exists($configuredOutDir)) {
                    $outDir = [IO.Path]::TrimEndingDirectorySeparator($configuredOutDir)
                }
            }
            if (-not (Test-Path -LiteralPath $outDir -PathType Container -ErrorAction Stop)) {
                New-Item -ItemType Directory -Path $outDir -Force -ErrorAction Stop | Out-Null
            }
            $outDir = '"{0}"' -f $outDir
            Start-Process explorer.exe -ArgumentList @($outDir) -ErrorAction Stop
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, "无法打开输出目录。$($_.Exception.Message)", '打开输出', 'OK', 'Warning')
        }
    })
    $btnOpenConfig.Add_Click({
        try {
            $cfgPath = Join-Path $Root 'config.json'
            if ([IO.File]::Exists($cfgPath)) {
                Start-Process explorer.exe -ArgumentList @("/select,`"$cfgPath`"") -ErrorAction Stop
            } else {
                Start-Process explorer.exe -ArgumentList @("`"$Root`"") -ErrorAction Stop
            }
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, "无法打开配置。$($_.Exception.Message)", '打开配置', 'OK', 'Warning')
        }
    })
    $btnQuality.Add_Click({
        try { Show-IUKQualityDialog $form $Root }
        catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '画质对比', 'OK', 'Warning')
        }
    })
    $btnExportManifest.Add_Click({
        $title = $btnExportManifest.Text
        $items = $state.Queue.ToArray()
        if ($items.Count -eq 0) {
            [void][System.Windows.Forms.MessageBox]::Show($form, '队列为空。', $title, 'OK', 'Information')
            return
        }

        try {
            $engine = $cmbEngine.Text
            if ($engine -notin 'ncnn', 'anime4kcpp', 'realcugan', 'comfyui') {
                throw "任务清单不支持 $engine 引擎。"
            }
            $selectedScale = switch ($engine) {
                'ncnn' { $cmbNcnnScale.Text }
                'realcugan' { $state.PluginPanels['realcugan'].Context.CmbScale.Text }
            }
            $scale = if ($selectedScale -in '2', '3', '4') { [int]$selectedScale } else { 2 }
            $outputRoot = $txtOutDir.Text.Trim()
            if ($chkAutoOut.Checked) { $outputRoot = '' }

            $jobs = @(for ($index = 0; $index -lt $items.Count; $index++) {
                $item = $items[$index]
                $id = 'queue-{0:D4}' -f ($index + 1)
                $inputPath = foreach ($property in 'InputPath', 'Path', 'SourcePath', 'FilePath', 'FullName') {
                    $candidate = [string]$item.$property
                    if (-not [string]::IsNullOrWhiteSpace($candidate)) {
                        $candidate
                        break
                    }
                }
                if (-not $inputPath) {
                    throw "队列第 $($index + 1) 项缺少输入路径。"
                }
                $inputPath = [IO.Path]::GetFullPath($inputPath, $Root)
                $parent = if ($outputRoot) { $outputRoot } else { [IO.Path]::GetDirectoryName($inputPath) }
                # Manifest jobs cannot share an output directory.
                [ordered]@{
                    id = $id
                    input = $inputPath
                    output_dir = [IO.Path]::Combine([IO.Path]::GetFullPath($parent, $Root), $id)
                    engine = $engine
                    scale = $scale
                    vram_gb = 8
                    precision = 'fp16'
                }
            })

            $dialog = [System.Windows.Forms.SaveFileDialog]::new()
            try {
                $dialog.Title = $title
                $dialog.Filter = 'JSON 任务清单 (*.json)|*.json'
                $dialog.DefaultExt = 'json'
                $dialog.FileName = 'queue-manifest.json'
                $dialog.RestoreDirectory = $true
                if ($dialog.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
                $manifestPath = $dialog.FileName
            } finally {
                $dialog.Dispose()
            }

            $json = ConvertTo-Json -InputObject ([ordered]@{ version = 1; jobs = $jobs }) -Depth 4 -ErrorAction Stop
            [IO.File]::WriteAllText($manifestPath, $json, [System.Text.UTF8Encoding]::new($false))
            [void][System.Windows.Forms.MessageBox]::Show($form, "已导出 $($jobs.Count) 项任务。`r`n$manifestPath", $title, 'OK', 'Information')
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, $title, 'OK', 'Warning')
        }
    })
    $btnImportManifest.Add_Click({
        $title = $btnImportManifest.Text
        try {
            $dialog = [System.Windows.Forms.OpenFileDialog]::new()
            try {
                $dialog.Title = $title
                $dialog.Filter = 'JSON 任务清单 (*.json)|*.json'
                $dialog.CheckFileExists = $true
                $dialog.RestoreDirectory = $true
                if ($dialog.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
                $manifestPath = $dialog.FileName
            } finally {
                $dialog.Dispose()
            }

            $json = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 -ErrorAction Stop
            $manifest = ConvertFrom-Json -InputObject $json -AsHashtable -NoEnumerate -ErrorAction Stop
            if ($manifest -isnot [System.Collections.IDictionary] -or
                1 -ne $manifest['version'] -or $manifest['jobs'] -isnot [array]) {
                throw '需要版本为 1 且包含任务列表的 JSON 清单。'
            }

            $manifestDir = [IO.Path]::GetDirectoryName($manifestPath)
            $paths = @(foreach ($job in $manifest['jobs']) {
                if ($job -isnot [System.Collections.IDictionary] -or
                    $job['input'] -isnot [string] -or [string]::IsNullOrWhiteSpace($job['input'])) { continue }

                try {
                    $path = [IO.Path]::GetFullPath($job['input'], $manifestDir)
                    if ([IO.File]::Exists($path)) { $path }
                } catch [System.ArgumentException], [System.NotSupportedException], [System.IO.IOException] {
                    continue
                }
            })

            $previousCount = $state.Queue.Count
            if ($paths.Count -gt 0) {
                & $enqueuePaths $paths
                & $refreshQueueUI
            }
            $added = $state.Queue.Count - $previousCount
            $skipped = $manifest['jobs'].Count - $added
            $icon = if ($skipped -gt 0) { 'Warning' } else { 'Information' }
            [void][System.Windows.Forms.MessageBox]::Show($form, "已导入 $added 项，跳过 $skipped 项。", $title, 'OK', $icon)
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, $title, 'OK', 'Warning')
        }
    })
    $btnManifest.Add_Click({
        try { Show-IUKManifestDialog $form $Root }
        catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '任务清单', 'OK', 'Warning')
        }
    })
    $btnExportPresets.Add_Click({
        $title = $btnExportPresets.Text
        try {
            $ErrorActionPreference = 'Stop'
            $dialog = [System.Windows.Forms.SaveFileDialog]::new()
            try {
                $dialog.Title = $title
                $dialog.Filter = 'Markdown 文件 (*.md)|*.md'
                $dialog.DefaultExt = 'md'
                $dialog.FileName = 'presets.md'
                $dialog.RestoreDirectory = $true
                if ($dialog.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
                & (Join-Path $Root 'Manage-Presets.ps1') -Action list -MdOut $dialog.FileName > $null
                if (-not $?) { throw '预设列表导出失败。' }
            } finally {
                $dialog.Dispose()
            }
            [void][System.Windows.Forms.MessageBox]::Show($form, '已导出预设列表。', $title, 'OK', 'Information')
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, $title, 'OK', 'Warning')
        }
    })
    $btnConfigValidation.Add_Click({
        try { Show-IUKConfigValidationDialog $form $Root }
        catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '配置检查', 'OK', 'Warning')
        }
    })
    $btnBenchmarkDiff.Add_Click({
        try { Show-IUKBenchmarkDiffDialog $form $Root }
        catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '基准对比', 'OK', 'Warning')
        }
    })
    $btnWatchPreview.Add_Click({
        try { Show-IUKWatchPreviewDialog $form $Root }
        catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '监视预览', 'OK', 'Warning')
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
            QualityButton = $btnQuality
            ExportManifestButton = $btnExportManifest
            ImportManifestButton = $btnImportManifest
            ManifestButton = $btnManifest
            ConfigValidationButton = $btnConfigValidation
            BenchmarkDiffButton = $btnBenchmarkDiff
            SavePresetButton = $btnSavePreset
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
