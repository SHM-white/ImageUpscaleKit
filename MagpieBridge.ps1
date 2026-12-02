param(
    [Parameter(Mandatory=$true)] [string]$InputPath,
    [string]$OutputPath,
    [ValidateSet('mode','family','effect')] [string]$SelectionType,
    [string]$Mode,
    [string]$Family,
    [string]$Tier,
    [string]$Effect,
    [string]$Preset,
    [string]$TargetScale,
    [string]$LogPath,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$ConfigPath = Join-Path $Root 'config.json'
$Cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
. (Join-Path $Root 'ConfigHelpers.ps1')
. (Join-Path $Root 'MagpieHelpers.ps1')

function Set-ObjProp($obj,[string]$Name,$Value) {
    if ($null -eq $obj) { return }
    if ($obj.PSObject.Properties[$Name]) { $obj.$Name = $Value }
    else { $obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force }
}
function New-DefaultProfile {
    [pscustomobject]@{
        scalingMode = 0
        captureMethod = 0
        multiMonitorUsage = 0
        graphicsCardId = [pscustomobject]@{ idx=-1; vendorId=0; deviceId=0 }
        frameRateLimiterEnabled = $false
        maxFrameRate = 60.0
        '3DGameMode' = $false
        captureTitleBar = $false
        adjustCursorSpeed = $false
        disableDirectFlip = $false
        cursorScaling = 2
        customCursorScaling = 1.0
        autoHideCursorEnabled = $true
        autoHideCursorDelay = 0.1
        croppingEnabled = $false
        cropping = [pscustomobject]@{ left=0; top=0; right=0; bottom=0 }
        outputAlignment = 4
    }
}
function New-SyntheticMagpieConfig($Effects) {
    $effectItems = @()
    foreach ($e in @($Effects)) {
        $item = [ordered]@{ name = [string]$e.name }
        if ($null -ne $e.scalingType) { $item.scalingType = [int]$e.scalingType }
        if ($null -ne $e.scale) { $item.scale = [ordered]@{ x=[double]$e.scale.x; y=[double]$e.scale.y } }
        if ($null -ne $e.parameters) {
            $params = [ordered]@{}
            foreach ($p in $e.parameters.PSObject.Properties) { $params[$p.Name] = [double]$p.Value }
            $item.parameters = $params
        }
        $effectItems += [pscustomobject]$item
    }

    return [pscustomobject]@{
        language = ''
        shortcuts = [pscustomobject]@{ scale=3137; windowedModeScale=3153; toolbar=3140 }
        allowScalingMaximized = $true
        showNotifyIcon = $false
        scalingModes = @([pscustomobject]@{ name='ImageUpscaleKit'; effects=$effectItems })
        profiles = @((New-DefaultProfile))
        overlay = [pscustomobject]@{ windows = [pscustomobject]@{} }
    }
}
function Build-MagpieConfigForModeFromOfficial($cfgObj, [string]$ModeName) {
    $modes = @($cfgObj.scalingModes)
    $modeIndex = -1
    for($i=0;$i -lt $modes.Count;$i++){ if([string]$modes[$i].name -eq $ModeName){ $modeIndex=$i; break } }
    if ($modeIndex -lt 0) { throw "Mode '$ModeName' not found in the Magpie configuration." }

    $profile0 = @($cfgObj.profiles)[0]
    if ($null -eq $profile0) { $profile0 = New-DefaultProfile }
    # ImageHost should always use the selected mode, even if a user rule matches pwsh.exe.
    Set-ObjProp $cfgObj 'profiles' @($profile0)
    Set-ObjProp $profile0 'scalingMode' $modeIndex

    if (-not $cfgObj.shortcuts) { Set-ObjProp $cfgObj 'shortcuts' ([pscustomobject]@{}) }
    Set-ObjProp $cfgObj.shortcuts 'scale' 3137
    Set-ObjProp $cfgObj.shortcuts 'windowedModeScale' 3153
    Set-ObjProp $cfgObj.shortcuts 'toolbar' 3140

    if (-not $cfgObj.overlay) { Set-ObjProp $cfgObj 'overlay' ([pscustomobject]@{}) }
    if (-not $cfgObj.overlay.windows) { Set-ObjProp $cfgObj.overlay 'windows' ([pscustomobject]@{}) }

    Set-ObjProp $cfgObj 'allowScalingMaximized' $true
    return $cfgObj
}

function Get-AutoMagpieTargetScale($Effects, [string]$EffectsDir) {
    $scale = 1.0
    foreach ($effectItem in $Effects) {
        $shader = Join-Path $EffectsDir ($effectItem.name + '.hlsl')
        $outputSize = if (Test-Path -LiteralPath $shader -PathType Leaf) {
            $outputTexture = Select-String -LiteralPath $shader -Pattern '^\s*Texture2D\s+OUTPUT\s*;' -Context 2,0 | Select-Object -First 1
            $outputTexture.Context.PreContext -join "`n"
        }
        # Fixed-size HLSL effects take precedence over any configured per-effect scale.
        if ($outputSize -match '^\s*//!\s*WIDTH\s+INPUT_WIDTH\s*\*\s*(\d+(?:\.\d+)?)\s*\n\s*//!\s*HEIGHT\s+INPUT_HEIGHT\s*\*\s*\1\s*$') {
            $scale *= [double]$Matches[1]
        } elseif ($effectItem.scalingType -eq 0 -and $effectItem.scale.x -gt 0 -and $effectItem.scale.x -eq $effectItem.scale.y) {
            $scale *= [double]$effectItem.scale.x
        }
    }
    if ($scale -gt 1.0) { return $scale }
    return 2.0
}

$mag = $Cfg.magpie
$MagpieExe = Resolve-IUKFilePath ([string]$mag.exe_path) $Root
$EffectsDir = if ($mag.effects_dir) { Resolve-IUKFilePath ([string]$mag.effects_dir) $Root }
              else { Join-Path (Split-Path -Parent $MagpieExe) 'effects' }
$ModeFile = if ($mag.mode_file) { Resolve-IUKFilePath ([string]$mag.mode_file) $Root }
            else { Join-Path $Root 'magpie_modes.json' }
$OfficialConfigFile = if ($mag.config_file) { Resolve-IUKFilePath ([string]$mag.config_file) $Root }
                      else { Join-Path (Split-Path -Parent $MagpieExe) 'config\config.json' }
$HostScript = Join-Path $Root 'ImageHost.ps1'
$inputs = Get-IUKImageInputs $InputPath @('.png','.jpg','.jpeg','.bmp','.gif','.tif','.tiff')
$inputItem = $inputs.Item
$suffix = [string]$Cfg.output_suffix
if (-not $OutputPath) {
    $OutputPath = if ($inputItem.PSIsContainer) { Get-IUKSiblingOutputPath $inputItem $suffix }
                  else { Join-Path $inputItem.DirectoryName ($inputItem.BaseName + $suffix + '.png') }
}
$OutputPath = Resolve-IUKFilePath $OutputPath
$isOutputDirectory = $inputItem.PSIsContainer -or (Test-Path -LiteralPath $OutputPath -PathType Container)
if ($isOutputDirectory -and (Test-Path -LiteralPath $OutputPath -PathType Leaf)) {
    throw "Batch output must be a directory: $OutputPath"
}
$jobs = @(foreach ($file in $inputs.Files) {
    $dest = if ($isOutputDirectory) { Join-Path $OutputPath ($file.BaseName + $suffix + '.png') } else { $OutputPath }
    if ($dest -eq $file.FullName) { throw "Output must not overwrite the input image: $dest" }
    @{
        input = $file.FullName
        output = $dest
        windowTitle = 'IUK_ImageHost_' + [guid]::NewGuid().ToString('N')
    }
})
Assert-IUKImageDestinations $jobs $inputs.Files

$backendExists = Test-Path -LiteralPath $MagpieExe -PathType Leaf
$effectsAvailable = Test-Path -LiteralPath $EffectsDir -PathType Container
if (-not $DryRun) {
    if (-not $backendExists) { throw "Magpie backend is not installed: $MagpieExe. Run Setup.cmd -Engine magpie." }
    if (-not $effectsAvailable) { throw "Magpie effects directory not found: $EffectsDir" }
}
$magpieVersion = if ($backendExists) { (Get-Item -LiteralPath $MagpieExe).VersionInfo.FileVersion }
$hasScreenshotHotkey = $backendExists -and (Test-IUKMagpieScreenshotHotkey $magpieVersion)
if (-not $DryRun -and -not $hasScreenshotHotkey) {
    throw 'Magpie screenshot hotkeys require v0.13.0-preview01 or newer. Run Setup.cmd -Engine magpie.'
}

$SelectedEffects = @()
$PresetCfg = $null
$magpieConfig = $null
$selectionSource = $ConfigPath
$selectionLabel = ''
if ($Preset) {
    $presetPath = Join-Path $Root 'magpie_presets' ($Preset + '.json')
    $PresetCfg = Read-IUKJsonFile $presetPath
    $SelectedEffects = @($PresetCfg.effects)
    $selectionSource = $presetPath
    $selectionLabel = "Preset: $Preset"
} else {
    if (-not $SelectionType) { $SelectionType = [string]$mag.selection_type }
    if (-not $SelectionType) { $SelectionType = 'mode' }
    if ($SelectionType -notin 'mode','family','effect') { throw "Invalid Magpie selection_type: $SelectionType. Use mode, family or effect." }

    if ($SelectionType -eq 'effect') {
        if (-not $Effect) { $Effect = [string]$mag.raw_effect }
        if (-not $Effect) { throw '未指定 Magpie 效果 / Specify a Magpie HLSL effect with -MagpieEffect.' }
        $SelectedEffects = @([pscustomobject]@{name=$Effect})
        $selectionLabel = "Effect: $Effect"
    } elseif ($SelectionType -eq 'family') {
        if (-not $Family) { $Family = [string]$mag.family }
        if (-not $Family) { throw '未指定 Magpie 效果族 / Specify a Magpie family with -MagpieFamily.' }
        if (-not $Tier) { $Tier = [string]$mag.tier }
        if ($effectsAvailable) { $SelectedEffects = @(Resolve-IUKFamilyEffect $Family $Tier $EffectsDir) }
        $selectionLabel = "Family: $Family / $Tier"
    } else {
        if (-not $Mode) { $Mode = [string]$mag.mode }
        if (-not $Mode) { throw '未指定 Magpie 模式 / Specify a Magpie mode with -MagpieMode.' }
        if (-not $Tier) { $Tier = [string]$mag.tier }
        $officialConfig = if (Test-Path -LiteralPath $OfficialConfigFile -PathType Leaf) {
            try { Read-IUKMagpieConfig $OfficialConfigFile }
            catch { Write-Warning "Could not read Magpie config $OfficialConfigFile. Using kit modes. $_" }
        }
        if ($officialConfig -and $Mode -in $officialConfig.scalingModes.name) {
            $magpieConfig = Build-MagpieConfigForModeFromOfficial $officialConfig $Mode
            $SelectedEffects = @($magpieConfig.scalingModes[$magpieConfig.profiles[0].scalingMode].effects)
            $selectionSource = $OfficialConfigFile
            $selectionLabel = "Mode: $Mode (Magpie config)"
        } else {
            $SelectedEffects = @(Resolve-IUKModeEffects $ModeFile $Mode $Tier $EffectsDir -AllowMissingEffectsDir:$DryRun)
            $selectionSource = $ModeFile
            $selectionLabel = "Mode: $Mode / $Tier (kit config)"
        }
    }
}
$selectionDeferred = $DryRun -and -not $effectsAvailable -and -not $magpieConfig -and
    -not $Preset -and $SelectionType -in 'mode','family' -and $SelectedEffects.Count -eq 0
if (-not $selectionDeferred -and (-not $SelectedEffects.Count -or '' -in @($SelectedEffects | ForEach-Object { [string]$_.name }))) {
    throw 'Selected Magpie mode/effect chain is empty or has an unnamed effect.'
}
$missingEffects = @()
if ($effectsAvailable) {
    $installedEffects = @(Get-IUKMagpieEffects $EffectsDir)
    $missingEffects = @($SelectedEffects | Where-Object { $_.name -notin $installedEffects } | ForEach-Object { $_.name })
}
if (-not $DryRun -and $missingEffects.Count) { throw "Magpie HLSL effects are not installed: $($missingEffects -join ', ')" }

if (-not $TargetScale) {
    $TargetScale = if ($null -ne $PresetCfg.target_scale) { [string]$PresetCfg.target_scale }
                   elseif ($mag.target_scale) { [string]$mag.target_scale }
                   else { 'auto' }
}
$windowedScale = $null
if (-not $TargetScale -or $TargetScale -eq 'auto') {
    if ($effectsAvailable) { $windowedScale = Get-AutoMagpieTargetScale $SelectedEffects $EffectsDir }
} else {
    $parsedScale = 0.0
    if (-not [double]::TryParse($TargetScale, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsedScale) -or
        -not [double]::IsFinite($parsedScale) -or $parsedScale -lt 1.0) {
        throw '无效的 Magpie 缩放倍率 / Magpie -Scale must be auto or a finite number of at least 1.0 (for example, 2.5).'
    }
    $windowedScale = $parsedScale
}

$magpieArgs = @('-t')
if ($DryRun) {
    $sources = @($ConfigPath)
    if ($selectionSource -ne $ConfigPath) { $sources += $selectionSource }
    $hostArgs = @('-NoProfile','-STA','-File',$HostScript,'-ImagePath','<input>','-WindowTitle','<windowTitle>')
    Write-IUKDryRunPlan magpie $sources $inputItem.FullName $OutputPath $jobs @{
        executableSource = $MagpieExe; installed = $backendExists; version = $magpieVersion
        screenshotHotkeySupported = $hasScreenshotHotkey
        executable = 'temp/magpie-job-<id>/Magpie.exe'; arguments = $magpieArgs
        portableConfig = 'temp/magpie-job-<id>/config/config.json'
        imageHost = @{ executable = 'pwsh.exe'; arguments = $hostArgs }
        selection = $selectionLabel; effects = $SelectedEffects; effectsDirectory = $EffectsDir
        effectsDirectoryAvailable = $effectsAvailable; selectionDeferred = $selectionDeferred; missingEffects = $missingEffects
        requestedScale = $TargetScale; windowedScale = $windowedScale
        scaleHotkey = 'Alt+Shift+Q'; screenshotHotkey = 'Alt+Shift+S'; screenshotFilenameTemplate = '%WT%'
    }
    return
}

if (-not $magpieConfig) { $magpieConfig = New-SyntheticMagpieConfig $SelectedEffects }
$profile = $magpieConfig.profiles[0]
Set-ObjProp $profile 'initialWindowedScaleFactor' 6 # Custom
Set-ObjProp $profile 'customInitialWindowedScaleFactor' $windowedScale
Set-ObjProp $magpieConfig 'alwaysRunAsAdmin' $false
Set-ObjProp $magpieConfig 'autoCheckForUpdates' $false
Set-ObjProp $magpieConfig 'showNotifyIcon' $true # Magpie only honors -t when the tray icon is enabled.

Write-Host "Engine: MagpieFX"
Write-Host $selectionLabel
Write-Host ("Windowed target scale: {0}x" -f $windowedScale)
Write-Host "Effects:"
$SelectedEffects | ForEach-Object { Write-Host "  $($_.name)" }

# Win32 helpers: find/activate Magpie windows and synthesize hotkeys.
$nativeCode = @'
using System;
using System.Runtime.InteropServices;
public static class IUKWin32 {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    public static IntPtr FindOwnedWindow(string cls, string title, uint processId) {
        // PowerShell string parameters can turn $null into ""; Win32 needs null to omit a filter.
        if (String.IsNullOrEmpty(cls)) cls = null;
        if (String.IsNullOrEmpty(title)) title = null;
        IntPtr window = IntPtr.Zero;
        while ((window = FindWindowEx(IntPtr.Zero, window, cls, title)) != IntPtr.Zero) {
            GetWindowThreadProcessId(window, out uint owner);
            if (owner == processId) return window;
        }
        return IntPtr.Zero;
    }
    public const uint KEYUP = 0x0002;
    public static void Hotkey(byte key) {
        keybd_event(0x12,0,0,UIntPtr.Zero); // ALT
        keybd_event(0x10,0,0,UIntPtr.Zero); // SHIFT
        keybd_event(key,0,0,UIntPtr.Zero);
        keybd_event(key,0,KEYUP,UIntPtr.Zero);
        keybd_event(0x10,0,KEYUP,UIntPtr.Zero);
        keybd_event(0x12,0,KEYUP,UIntPtr.Zero);
    }
}
'@
if (-not ('IUKWin32' -as [type])) { Add-Type -TypeDefinition $nativeCode }

function Start-PwshChild([object[]]$ArgumentList) {
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName='pwsh.exe'
    $psi.UseShellExecute=$false
    $psi.CreateNoWindow=$true
    $psi.RedirectStandardOutput=$true
    $psi.RedirectStandardError=$true
    $psi.StandardOutputEncoding=[Text.Encoding]::UTF8
    $psi.StandardErrorEncoding=[Text.Encoding]::UTF8
    foreach($a in $ArgumentList){[void]$psi.ArgumentList.Add([string]$a)}
    return [Diagnostics.Process]::Start($psi)
}

function Wait-Window([string]$ClassName, [string]$Title, [int]$TimeoutMs, [Diagnostics.Process]$Process) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($Process.HasExited) { return [IntPtr]::Zero }
        $window = [IUKWin32]::FindOwnedWindow($ClassName, $Title, $Process.Id)
        if ($window -ne [IntPtr]::Zero) { return $window }
        Start-Sleep -Milliseconds 100
    } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
    return [IntPtr]::Zero
}

function Set-CaptureForeground([IntPtr]$Window, [int]$DelayMs) {
    [void][IUKWin32]::SetForegroundWindow($Window)
    Start-Sleep -Milliseconds $DelayMs
    if ([IUKWin32]::GetForegroundWindow() -ne $Window) {
        throw 'Magpie capture could not activate its window. Keep the desktop unlocked and retry without switching windows.'
    }
}

function Stop-CaptureProcess([Diagnostics.Process]$Process) {
    if (-not $Process) { return $true }
    try {
        if (-not $Process.HasExited) { $Process.Kill($true) }
        return $Process.WaitForExit(5000)
    } catch {
        Write-Warning "Could not stop capture process $($Process.Id): $_"
        return $false
    } finally { $Process.Dispose() }
}

function Get-MagpieProcessIdentity([Diagnostics.Process]$Process) {
    return @{ pid = $Process.Id; startTicks = $Process.StartTime.ToUniversalTime().Ticks }
}

function Save-MagpieJobOwner([string]$Directory, $Owner) {
    $pending = Join-Path $Directory 'owner.json.pending'
    [IO.File]::WriteAllText($pending, ($Owner | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    [IO.File]::Move($pending, (Join-Path $Directory 'owner.json'), $true)
}

function Test-MagpieProcessGone($Identity) {
    if (-not $Identity -or [int]$Identity.pid -le 0 -or [long]$Identity.startTicks -le 0) { return $false }
    try { $process = [Diagnostics.Process]::GetProcessById([int]$Identity.pid) }
    catch [ArgumentException] { return $true }
    try {
        return $process.HasExited -or $process.StartTime.ToUniversalTime().Ticks -ne [long]$Identity.startTicks
    } finally {
        $process.Dispose()
    }
}

function Test-MagpieJobTree([string]$Directory) {
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Directory)
    while ($pending.Count) {
        $path = $pending.Pop()
        $attributes = [IO.File]::GetAttributes($path)
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
        if ($attributes -band [IO.FileAttributes]::Directory) {
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($path)) { $pending.Push($child) }
        }
    }
    return $true
}

function Test-MagpieRuntimeHasChild([string]$Directory) {
    foreach ($name in 'Magpie','Magpie.TouchHelper','TouchHelper') {
        $processes = [Diagnostics.Process]::GetProcessesByName($name)
        try {
            foreach ($process in $processes) {
                if ($process.HasExited) { continue }
                $exePath = $process.MainModule.FileName
                if (-not $exePath -and -not $process.HasExited) { throw "Cannot determine the executable path of PID $($process.Id)." }
                if ($exePath -eq (Join-Path $Directory "$name.exe")) { return $true }
            }
        } finally {
            foreach ($process in $processes) { $process.Dispose() }
        }
    }
    return $false
}

function Remove-StaleMagpieJobs([string]$TempRoot, [string]$LogFile) {
    $cutoff = [DateTime]::UtcNow.AddMinutes(-10)
    foreach ($candidate in Get-ChildItem -LiteralPath $TempRoot -Directory -Filter 'magpie-job-*' -Force) {
        if ($candidate.Name -notmatch '\Amagpie-job-[0-9a-f]{32}\z' -or
            ($candidate.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        try {
            $marker = Get-Item -LiteralPath (Join-Path $candidate.FullName 'owner.json') -ErrorAction SilentlyContinue
            if (-not $marker -or $marker.PSIsContainer -or $marker.LastWriteTimeUtc -gt $cutoff -or
                ($marker.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
            $owner = Get-Content -LiteralPath $marker.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($owner.version -ne 1 -or $owner.job -cne $candidate.Name -or
                $owner.launching -isnot [bool] -or $owner.launching -or -not (Test-MagpieProcessGone $owner.bridge)) { continue }
            if ($owner.magpie -and -not (Test-MagpieProcessGone $owner.magpie)) { continue }
            if ($owner.imageHost -and -not (Test-MagpieProcessGone $owner.imageHost)) { continue }
            if (Test-MagpieRuntimeHasChild $candidate.FullName) { continue }
            if (-not (Test-MagpieJobTree $candidate.FullName)) { continue }
            Remove-IUKJobDirectory $Root $candidate.FullName 'magpie-job'
            if (-not [IO.Directory]::Exists($candidate.FullName)) {
                Write-IUKRunLog $LogFile 'magpie' "Reclaimed stale job: $($candidate.FullName)"
            }
        } catch {
            Write-Warning "Could not verify or reclaim Magpie job '$($candidate.FullName)': $_"
        }
    }
}

$tempRoot = [IO.Path]::GetFullPath((Join-Path $Root 'temp'))
$runtimeDir = Join-Path $tempRoot ('magpie-job-' + [guid]::NewGuid().ToString('N'))
$runtimeExe = Join-Path $runtimeDir 'Magpie.exe'
$shotDir = Join-Path $runtimeDir 'screenshots'
$magpieProcess = $null
$hasLock = $false
$runtimeCreated = $false
$hostStopped = $true
$logFile = New-IUKRunLog $Root 'magpie' $LogPath
$mutex = [Threading.Mutex]::new($false, 'Local\ImageUpscaleKit.MagpieCapture')
try {
    # Magpie's singleton and shortcuts are shared by all captures in the Windows session.
    try { $hasLock = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $hasLock = $true }
    if (-not $hasLock) { throw 'Another ImageUpscaleKit Magpie capture is running in this session.' }

    [void][IO.Directory]::CreateDirectory($tempRoot)
    if ([IO.File]::GetAttributes($tempRoot) -band [IO.FileAttributes]::ReparsePoint) {
        throw "Magpie temporary root must be a regular directory: $tempRoot"
    }
    Remove-StaleMagpieJobs $tempRoot $logFile
    Initialize-IUKJobDirectory $runtimeDir
    $runtimeCreated = $true
    $bridge = [Diagnostics.Process]::GetCurrentProcess()
    try {
        $sessionId = $bridge.SessionId
        $owner = @{ version = 1; job = (Split-Path -Leaf $runtimeDir); bridge = (Get-MagpieProcessIdentity $bridge); launching = $false; magpie = $null; imageHost = $null }
    } finally { $bridge.Dispose() }
    Save-MagpieJobOwner $runtimeDir $owner
    Write-IUKRunLog $logFile 'magpie' "Capture job: $runtimeDir | $selectionLabel | Magpie $magpieVersion"
    Copy-IUKMagpieAssetTree $MagpieExe $runtimeExe
    Copy-IUKMagpieAssetTree $EffectsDir (Join-Path $runtimeDir 'effects')
    $sourceDir = Split-Path -Parent $MagpieExe
    $assets = Join-Path $sourceDir 'assets'
    if (Test-Path -LiteralPath $assets -PathType Container) {
        Copy-IUKMagpieAssetTree $assets (Join-Path $runtimeDir 'assets')
    }
    foreach ($dependency in Get-ChildItem -LiteralPath $sourceDir -File) {
        if ($dependency.Extension -in '.dll','.pri','.mui' -or $dependency.Name -in 'Magpie.TouchHelper.exe','TouchHelper.exe') {
            Copy-IUKMagpieAssetTree $dependency.FullName (Join-Path $runtimeDir $dependency.Name)
        }
    }

    # Magpie changes CWD to its EXE directory and needs config/config.json present to enter portable mode.
    # Materialize a fresh config and regular asset copies; the original installation is only read.
    Set-IUKMagpieCaptureConfig $magpieConfig $shotDir
    $runtimeConfigDir = Join-Path $runtimeDir 'config'
    [void][IO.Directory]::CreateDirectory($runtimeConfigDir)
    [void][IO.Directory]::CreateDirectory($shotDir)
    $magpieConfig | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath (Join-Path $runtimeConfigDir 'config.json') -Encoding utf8NoBOM

    $existing = [Diagnostics.Process]::GetProcessesByName('Magpie')
    try {
        foreach ($process in $existing) {
            if (-not $process.HasExited -and $process.SessionId -eq $sessionId) {
                throw "Magpie is already running in this session (PID $($process.Id)). Close it before trying again."
            }
        }
    } finally {
        foreach ($process in $existing) { $process.Dispose() }
    }

    $owner.launching = $true
    Save-MagpieJobOwner $runtimeDir $owner
    $magpieProcess = Start-Process -FilePath $runtimeExe -WorkingDirectory $runtimeDir -ArgumentList $magpieArgs -WindowStyle Hidden -PassThru -ErrorAction Stop
    if ($magpieProcess.HasExited) { throw "Magpie exited during startup (code $($magpieProcess.ExitCode))." }
    $owner.magpie = Get-MagpieProcessIdentity $magpieProcess
    $owner.launching = $false
    Save-MagpieJobOwner $runtimeDir $owner
    Start-Sleep -Milliseconds ([int]$mag.startup_wait_ms)
    if ($magpieProcess.HasExited) { throw "Magpie exited during startup (code $($magpieProcess.ExitCode))." }
    Write-Host "Capture: Alt+Shift+S (Magpie $magpieVersion)"

    $index = 0
    foreach ($job in $jobs) {
        $index++
        $fileName = [IO.Path]::GetFileName($job.input)
        Write-Host "[$index/$($jobs.Count)] MagpieFX: $fileName"
        Write-IUKRunLog $logFile 'magpie' "Processing: $($job.input) -> $($job.output)"

        $imageHostProcess = $null
        try {
            $owner.launching = $true
            Save-MagpieJobOwner $runtimeDir $owner
            $imageHostProcess = Start-PwshChild @('-NoProfile','-STA','-File',$HostScript,'-ImagePath',$job.input,'-WindowTitle',$job.windowTitle)
            $hostOutputTask = $imageHostProcess.StandardOutput.ReadToEndAsync()
            $hostErrorTask = $imageHostProcess.StandardError.ReadToEndAsync()
            if (-not $imageHostProcess.HasExited) {
                $owner.imageHost = Get-MagpieProcessIdentity $imageHostProcess
            }
            $owner.launching = $false
            Save-MagpieJobOwner $runtimeDir $owner
            $src = Wait-Window '' $job.windowTitle 15000 $imageHostProcess
            if ($src -eq [IntPtr]::Zero) {
                if ($imageHostProcess.HasExited) {
                    $hostDetails = ($hostErrorTask.GetAwaiter().GetResult() + "`n" + $hostOutputTask.GetAwaiter().GetResult()).Trim()
                    throw "Image host exited with code $($imageHostProcess.ExitCode) for $fileName.`n$hostDetails"
                }
                throw "Image host window did not appear within 15 seconds for $fileName (PID $($imageHostProcess.Id))."
            }
            Set-CaptureForeground $src 250
            [IUKWin32]::Hotkey([byte][char]'Q')
            $scaleWindow = Wait-Window 'Window_Magpie_967EB565-6F73-4E94-AE53-00CC42592A22' '' 7000 $magpieProcess
            if ($scaleWindow -eq [IntPtr]::Zero) { throw 'Magpie scaling window did not appear.' }
            Start-Sleep -Milliseconds ([int]$mag.scale_wait_ms)

            # Magpie's scaling window is non-activating. Its global hotkey captures the running scaling session.
            Set-CaptureForeground $src 150
            [IUKWin32]::Hotkey([byte][char]'S')
            $shot = Wait-IUKMagpieScreenshot $shotDir $job.windowTitle ([int]$mag.screenshot_wait_ms)

            if ($magpieProcess.HasExited) { throw "Magpie exited during capture (code $($magpieProcess.ExitCode))." }
            Publish-IUKImageFile $shot.FullName $job.output
            Write-Host "  -> $($job.output)" -ForegroundColor Green
            if ([IUKWin32]::IsWindow($scaleWindow)) { [IUKWin32]::Hotkey([byte][char]'Q') }
        } finally {
            $hostStopped = Stop-CaptureProcess $imageHostProcess
        }
        if (-not $hostStopped) { throw "ImageHost did not exit for $fileName." }
        $owner.imageHost = $null
        Save-MagpieJobOwner $runtimeDir $owner

        # Closing the source should also close its scaling window before the next image starts.
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while ([IUKWin32]::IsWindow($scaleWindow) -and $timer.ElapsedMilliseconds -lt 3000) {
            Start-Sleep -Milliseconds 100
        }
        if ([IUKWin32]::IsWindow($scaleWindow)) { throw 'Magpie did not release the scaling window after ImageHost exited.' }
    }
} catch {
    $message = $_.Exception.Message
    if ($magpieProcess) {
        if ($magpieProcess.HasExited) { $message += "`nMagpie exit code: $($magpieProcess.ExitCode)" }
        $log = Join-Path $runtimeDir 'logs\magpie.log'
        if (Test-Path -LiteralPath $log -PathType Leaf) {
            $logTail = Get-Content -LiteralPath $log -Encoding UTF8 -Tail 12 -ErrorAction SilentlyContinue
            if ($logTail) { $message += "`n" + ($logTail -join "`n") }
        }
    }
    Write-IUKFailureLog $logFile 'magpie' $message
    throw "Magpie capture failed. Log: $logFile`n$message"
} finally {
    try {
        $stopped = Stop-CaptureProcess $magpieProcess
        if ($runtimeCreated) {
            if ($stopped -and $hostStopped) {
                try {
                    if (Test-MagpieRuntimeHasChild $runtimeDir) { throw 'A process still uses the job directory.' }
                    if (-not (Test-MagpieJobTree $runtimeDir)) { throw 'Job contains a reparse point.' }
                    Remove-IUKJobDirectory $Root $runtimeDir 'magpie-job'
                } catch { Write-Warning "Magpie runtime could not be cleaned up: $runtimeDir. $_" }
            } else {
                Write-Warning "Magpie runtime could not be cleaned up: $runtimeDir"
            }
        }
    } finally {
        if ($hasLock) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
