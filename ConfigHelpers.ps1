function Get-IUKDefaultLocalConfig {
    return [pscustomobject]@{
        active_instance = 'default'
        instances = @(
            [pscustomobject]@{
                name = 'default'
                mode = 'connect'
                api_url = 'http://127.0.0.1:8188'
                install_dir = ''
                python_path = ''
                startup_script = ''
                startup_args = ''
                gpu_hint = 'auto'
                auto_connect = $false
            }
        )
    }
}

function Resolve-IUKFilePath([string]$Path, [string]$BasePath = (Get-Location).ProviderPath) {
    return [IO.Path]::GetFullPath($Path, $BasePath)
}

function Get-IUKImageInputs([string]$Path, [string[]]$Extensions, [switch]$RequireSupportedExtension) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) {
        throw "输入路径不存在 / Input path does not exist: $Path"
    }
    $item = Get-Item -LiteralPath $Path
    $files = if ($item.PSIsContainer) {
        Get-ChildItem -LiteralPath $item.FullName -File |
            Where-Object { -not $Extensions -or $_.Extension -in $Extensions } |
            Sort-Object Name
    } else {
        if ($RequireSupportedExtension -and $item.Extension -notin $Extensions) {
            throw "不支持的输入格式 / Unsupported image format: $($item.Extension). Use $($Extensions -join ', ')."
        }
        $item
    }
    if (-not $files) { throw "未找到可处理的图片 / No supported images found: $($item.FullName)" }
    return @{ Item = $item; Files = @($files) }
}

function Get-IUKSiblingOutputPath([IO.DirectoryInfo]$InputDirectory, [string]$Suffix) {
    if (-not $InputDirectory.Parent) {
        throw "请为根目录输入指定 -OutputPath / Specify -OutputPath when the input is a drive or share root: $($InputDirectory.FullName)"
    }
    return Join-Path $InputDirectory.Parent.FullName ($InputDirectory.Name + $Suffix)
}

function Write-IUKDryRunPlan([string]$Engine, [string[]]$ConfigSources, [string]$InputPath, [string]$OutputPath, [object[]]$Files, $Invocation) {
    [ordered]@{
        mode = 'dry-run'
        engine = $Engine
        configSources = $ConfigSources
        inputPath = $InputPath
        outputPath = $OutputPath
        files = $Files
        invocation = $Invocation
    } | ConvertTo-Json -Depth 100
}

function Normalize-IUKLocalConfig($Obj) {
    $def = Get-IUKDefaultLocalConfig
    if ($null -eq $Obj) { return $def }
    if ($Obj.ui.output_dir -is [string]) {
        $def | Add-Member -NotePropertyName ui -NotePropertyValue ([pscustomobject]@{
            output_dir = $Obj.ui.output_dir
        })
    }
    $clean = [System.Collections.Generic.List[object]]::new()
    foreach ($inst in @($Obj.instances)) {
        if (-not $inst -or [string]::IsNullOrWhiteSpace([string]$inst.name)) { continue }
        [void]$clean.Add([pscustomobject]@{
            name = [string]$inst.name
            mode = if ($inst.mode -in @('connect', 'managed')) { [string]$inst.mode } else { 'connect' }
            api_url = if ($inst.api_url) { ([string]$inst.api_url).TrimEnd('/') } else { 'http://127.0.0.1:8188' }
            install_dir = [string]($inst.install_dir ?? '')
            python_path = [string]($inst.python_path ?? '')
            startup_script = [string]($inst.startup_script ?? '')
            startup_args = [string]($inst.startup_args ?? '')
            gpu_hint = if ($inst.gpu_hint) { [string]$inst.gpu_hint } else { 'auto' }
            auto_connect = [bool]$inst.auto_connect
        })
    }
    if ($clean.Count -gt 0) {
        $def.instances = $clean.ToArray()
        $def.active_instance = if ($Obj.active_instance -in $def.instances.name) {
            [string]$Obj.active_instance
        } else { $clean[0].name }
    }
    return $def
}

function Get-IUKConfig {
    param(
        [string]$Root = $PSScriptRoot
    )
    $sharedPath = Join-Path $Root 'config.json'
    if (-not (Test-Path -LiteralPath $sharedPath -PathType Leaf)) {
        throw "Shared config not found: $sharedPath"
    }
    $shared = Get-Content -LiteralPath $sharedPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -NoEnumerate -ErrorAction Stop
    if ($shared -isnot [pscustomobject]) { throw 'config.json must contain a JSON object.' }

    $localPath = Join-Path $Root 'config.local.json'
    $localExists = Test-Path -LiteralPath $localPath -PathType Leaf
    $local = $null
    $localReadError = $false
    $localSource = 'Built-in ComfyUI instance defaults'
    if ($localExists) {
        try {
            $rawLocal = Get-Content -LiteralPath $localPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -NoEnumerate -ErrorAction Stop
            if ($rawLocal -isnot [pscustomobject]) { throw 'config.local.json must contain a JSON object.' }
            $local = Normalize-IUKLocalConfig $rawLocal
            $localSource = $localPath
        } catch {
            $localReadError = $true
            $local = Get-IUKDefaultLocalConfig
        }
    } else {
        $local = Get-IUKDefaultLocalConfig
    }

    return [pscustomobject]@{
        Shared = $shared
        Local = $local
        SharedPath = $sharedPath
        LocalPath = $localPath
        LocalExists = $localExists
        LocalReadError = $localReadError
        LocalSource = $localSource
    }
}

$Script:IUKLocalOnlyConfigKeys = @(
    'local_comfyui', 'comfyui_local_dir', 'instances', 'active_instance', 'install_dir',
    'api_url', 'python_path', 'startup_script', 'startup_args', 'gpu_hint', 'auto_connect'
)

function Test-IUKMachinePath([string]$Value) {
    return $Value -match '(?i)(?<![\w/\\])[a-z]:[/\\]|(?<!:)\\\\[^\\/\s]+[/\\]|^\s*[/\\]|\bfile:/'
}

function Find-IUKSharedConfigLeaks($Value, [string]$Field = '$') {
    if ($Value -is [System.Collections.IDictionary]) {
        foreach ($entry in $Value.GetEnumerator()) {
            $key = $entry.Key
            $child = "$Field.$key"
            if (Test-IUKMachinePath $key) {
                [pscustomobject]@{ Field = $Field; Code = 'absolute_path'; Message = 'An object key contains a machine-specific path.' }
            } elseif ($key -in $Script:IUKLocalOnlyConfigKeys) {
                [pscustomobject]@{ Field = $child; Code = 'local_only_key'; Message = 'Store machine-specific settings in config.local.json.' }
            } else {
                Find-IUKSharedConfigLeaks $entry.Value $child
            }
        }
    } elseif ($Value -is [array]) {
        for ($i = 0; $i -lt $Value.Count; $i++) {
            Find-IUKSharedConfigLeaks $Value[$i] "$Field[$i]"
        }
    } elseif ($Value -is [string] -and (Test-IUKMachinePath $Value)) {
        [pscustomobject]@{ Field = $Field; Code = 'absolute_path'; Message = 'Use a repository-relative path in shared config.' }
    }
}

function Write-IUKConfigFile([string]$Root, [string]$Name, [string]$JsonText) {
    $directory = (Resolve-Path -LiteralPath $Root -ErrorAction Stop).ProviderPath
    $destination = Join-Path $directory $Name
    $tempFile = Join-Path $directory ('.' + $Name + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($tempFile, $JsonText + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
        [IO.File]::Move($tempFile, $destination, $true)
    } finally {
        [IO.File]::Delete($tempFile)
    }
}

function Save-IUKSharedConfig {
    param(
        [Parameter(Mandatory = $true)] $SharedCfg,
        [string]$Root = $PSScriptRoot
    )
    $clone = ConvertFrom-Json -InputObject (ConvertTo-Json -InputObject $SharedCfg -Depth 100 -WarningAction Stop) -AsHashtable -NoEnumerate -ErrorAction Stop
    if ($clone -isnot [System.Collections.IDictionary]) { throw 'Shared config must be a JSON object.' }
    foreach ($key in $Script:IUKLocalOnlyConfigKeys) {
        if ($clone.Contains($key)) { [void]$clone.Remove($key) }
    }
    $leaks = @(Find-IUKSharedConfigLeaks $clone)
    if ($leaks.Count) {
        $details = $leaks | ForEach-Object { "$($_.Field) - $($_.Message)" }
        throw ("Unsafe shared config:`n" + ($details -join "`n"))
    }
    Write-IUKConfigFile $Root 'config.json' (ConvertTo-Json -InputObject $clone -Depth 100)
}

function Save-IUKLocalConfig {
    param(
        [Parameter(Mandatory = $true)] $LocalCfg,
        [string]$Root = $PSScriptRoot
    )
    $norm = Normalize-IUKLocalConfig $LocalCfg
    Write-IUKConfigFile $Root 'config.local.json' (ConvertTo-Json -InputObject $norm -Depth 12)
    return $norm
}

function Get-IUKActiveComfyInstance {
    param(
        [Parameter(Mandatory = $true)] $LocalCfg,
        [string]$InstanceName
    )
    $norm = Normalize-IUKLocalConfig $LocalCfg
    $targetName = if ($InstanceName) { $InstanceName } else { [string]$norm.active_instance }
    $match = @($norm.instances | Where-Object { $_.name -eq $targetName }) | Select-Object -First 1
    if ($match) { return $match }
    return @($norm.instances)[0]
}

function Set-IUKComfyInstance {
    param(
        [Parameter(Mandatory = $true)] $LocalCfg,
        [Parameter(Mandatory = $true)] $Instance,
        [switch]$SetActive
    )
    $norm = Normalize-IUKLocalConfig $LocalCfg
    $list = [System.Collections.Generic.List[object]]::new()
    $replaced = $false
    foreach ($existing in @($norm.instances)) {
        if ($existing.name -eq [string]$Instance.name) {
            [void]$list.Add($Instance)
            $replaced = $true
        } else {
            [void]$list.Add($existing)
        }
    }
    if (-not $replaced) { [void]$list.Add($Instance) }
    if ($SetActive) { $norm.active_instance = [string]$Instance.name }
    $norm.instances = $list.ToArray()
    return Normalize-IUKLocalConfig $norm
}
