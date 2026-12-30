#Requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$Json,
    [switch]$Strict,
    [string]$MdOut,
    [string]$CsvOut = '',
    [string]$JsonOut = ''
)

. (Join-Path $PSScriptRoot 'ConfigHelpers.ps1')

$issues = [System.Collections.Generic.List[object]]::new()
$documents = @{}
$workflowPairs = @{}

function Add-Issue([string]$File, [string]$Field, [string]$Code, [string]$Message, [string]$Severity = 'error') {
    $issues.Add([pscustomobject]@{
        severity = $Severity
        file = $File
        field = $Field
        code = $Code
        message = $Message
    })
}

function Read-ConfigObject([string]$File) {
    if ($documents.ContainsKey($File)) { return $documents[$File] }
    $documents[$File] = $null
    $path = Join-Path $PSScriptRoot $File
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Add-Issue $File '$' 'missing_file' '找不到 JSON 文件。'
        return
    }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop
        # ConvertFrom-Json alone accepts comments and trailing commas.
        $doc = [System.Text.Json.JsonDocument]::Parse([string]$raw, [System.Text.Json.JsonDocumentOptions]::new())
        $doc.Dispose()
        $object = ConvertFrom-Json -InputObject $raw -AsHashtable -NoEnumerate -ErrorAction Stop
        if ($object -isnot [System.Collections.IDictionary]) {
            Add-Issue $File '$' 'invalid_type' 'JSON 根节点必须是对象。'
            return
        }
        $documents[$File] = $object
        return $object
    } catch {
        $cause = $_.Exception.GetBaseException()
        $location = if ($cause -is [System.Text.Json.JsonException]) {
            "（第 $($cause.LineNumber + 1) 行，字节位置 $($cause.BytePositionInLine + 1)）"
        }
        Add-Issue $File '$' 'invalid_json' "无法读取或解析 JSON$location。"
    }
}

function Test-ValueType($Value, [string]$Type) {
    switch ($Type) {
        'object' { return $Value -is [System.Collections.IDictionary] }
        'array' { return $Value -is [array] }
        'string' { return $Value -is [string] }
        'text' { return $Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value) }
        'bool' { return $Value -is [bool] }
        'int' { return ($Value -is [int] -or $Value -is [long]) -and $Value -ge [int]::MinValue -and $Value -le [int]::MaxValue }
        'float' { return $Value -is [int] -or $Value -is [long] -or ($Value -is [double] -and [double]::IsFinite($Value)) }
        'scale' { return (Test-ValueType $Value 'text') -or (Test-ValueType $Value 'int') }
        'http' {
            $uri = $null
            return $Value -is [string] -and [Uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -in 'http', 'https'
        }
        'https' {
            $uri = $null
            return $Value -is [string] -and [Uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -eq 'https'
        }
    }
}

function Test-Field {
    param(
        [string]$File, $Object, [string]$At, [string]$Name, [string]$Type,
        [switch]$Required, [string[]]$Allowed, [string]$Pattern,
        $Min = $null, $Max = $null
    )
    $field = "$At.$Name"
    if (-not $Object.Contains($Name)) {
        if ($Required) { Add-Issue $File $field 'required_field' '缺少必填字段。' }
        return $false
    }
    $value = $Object[$Name]
    if (-not (Test-ValueType $value $Type)) {
        Add-Issue $File $field 'invalid_type' "字段类型或格式应为 $Type。"
        return $false
    }
    if (($Allowed -and [string]$value -notin $Allowed) -or ($Pattern -and $value -notmatch $Pattern) -or
        ($null -ne $Min -and $value -lt $Min) -or ($null -ne $Max -and $value -gt $Max)) {
        $expected = if ($Allowed) { $Allowed -join ', ' }
                    elseif ($Pattern) { $Pattern }
                    else { "$(if ($null -ne $Min) { "最小值 $Min" }) $(if ($null -ne $Max) { "最大值 $Max" })".Trim() }
        Add-Issue $File $field 'invalid_value' "字段取值不符合要求（$expected）。"
        return $false
    }
    return $true
}

function Test-SharedConfig($Config) {
    $file = 'config.json'
    foreach ($leak in Find-IUKSharedConfigLeaks $Config) {
        Add-Issue $file $leak.Field $leak.Code $leak.Message
    }
    $null = Test-Field $file $Config '$' engine text -Required -Allowed @('ncnn', 'magpie', 'anime4kcpp', 'realcugan', 'comfyui')
    $null = Test-Field $file $Config '$' output_suffix string -Pattern '\A[^<>:"/\\|?*\x00-\x1f]*\z'
    $gpuPattern = '\A(?:auto|[0-9]+(?:,[0-9]+)*)\z'
    $threadPattern = '\A0*[1-9][0-9]*:0*[1-9][0-9]*(?:,0*[1-9][0-9]*)*:0*[1-9][0-9]*\z'
    if (Test-Field $file $Config '$' ncnn object -Required) {
        $section = $Config.ncnn
        foreach ($key in 'backend_path', 'model_dir', 'model') { $null = Test-Field $file $section '$.ncnn' $key text -Required }
        $null = Test-Field $file $section '$.ncnn' scale scale -Required -Allowed @('auto', '2', '3', '4')
        $null = Test-Field $file $section '$.ncnn' format text -Required -Allowed @('png', 'jpg', 'webp')
        $null = Test-Field $file $section '$.ncnn' gpu string -Pattern "^(?:$gpuPattern)?$"
        $null = Test-Field $file $section '$.ncnn' threads string -Pattern "^(?:$threadPattern)?$"
        if ((Test-Field $file $section '$.ncnn' tile int -Min 0) -and $section.tile -gt 0 -and $section.tile -lt 32) {
            Add-Issue $file '$.ncnn.tile' 'invalid_value' 'Tile 必须为 0（自动）或至少 32。'
        }
        foreach ($key in 'tta', 'verbose') { $null = Test-Field $file $section '$.ncnn' $key bool }
    }
    if (Test-Field $file $Config '$' magpie object -Required) {
        $section = $Config.magpie
        $null = Test-Field $file $section '$.magpie' exe_path text -Required
        foreach ($key in 'effects_dir', 'config_file', 'mode_file', 'tier') {
            $null = Test-Field $file $section '$.magpie' $key string
        }
        $null = Test-Field $file $section '$.magpie' selection_type text -Allowed @('mode', 'family', 'effect')
        $selection = [string]($section.selection_type ?? 'mode')
        $null = Test-Field $file $section '$.magpie' mode text -Required:($selection -eq 'mode')
        $null = Test-Field $file $section '$.magpie' family text -Required:($selection -eq 'family')
        $null = Test-Field $file $section '$.magpie' raw_effect text -Required:($selection -eq 'effect')
        if ($section.Contains('target_scale') -and -not ($section.target_scale -is [string] -and $section.target_scale -eq 'auto')) {
            $parsed = 0.0
            $target = $section.target_scale
            if (-not ((Test-ValueType $target 'text') -or (Test-ValueType $target 'float')) -or
                -not [double]::TryParse([string]$target, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed) -or
                -not [double]::IsFinite($parsed) -or $parsed -lt 1.0) {
                Add-Issue $file '$.magpie.target_scale' 'invalid_value' '倍率必须为 auto 或不小于 1 的有限数值。'
            }
        }
        foreach ($key in 'startup_wait_ms', 'scale_wait_ms', 'screenshot_wait_ms') {
            $min = if ($key -eq 'screenshot_wait_ms') { 1 } else { 0 }
            $null = Test-Field $file $section '$.magpie' $key int -Min $min
        }
    }
    if (Test-Field $file $Config '$' anime4kcpp object) {
        $section = $Config.anime4kcpp
        foreach ($key in 'backend_path', 'model') { $null = Test-Field $file $section '$.anime4kcpp' $key text }
        $null = Test-Field $file $section '$.anime4kcpp' processor text -Allowed @('auto', 'cpu', 'opencl', 'cuda')
        $null = Test-Field $file $section '$.anime4kcpp' existing_output text -Allowed @('rename', 'overwrite', 'error')
        $null = Test-Field $file $section '$.anime4kcpp' device int -Min 0 -Max 65535
        $null = Test-Field $file $section '$.anime4kcpp' batch_size int -Min 1 -Max 256
    }
    if (Test-Field $file $Config '$' realcugan object) {
        $section = $Config.realcugan
        $null = Test-Field $file $section '$.realcugan' backend_path text
        $null = Test-Field $file $section '$.realcugan' model text -Allowed @('models-se', 'models-pro', 'models-nose')
        $null = Test-Field $file $section '$.realcugan' scale scale -Allowed @('2', '3', '4')
        $null = Test-Field $file $section '$.realcugan' noise_level int -Min -1 -Max 3
        $null = Test-Field $file $section '$.realcugan' sync_gap int -Min 0 -Max 3
        $null = Test-Field $file $section '$.realcugan' tile int -Min 0
        $null = Test-Field $file $section '$.realcugan' format text -Allowed @('png', 'jpg', 'webp')
        $null = Test-Field $file $section '$.realcugan' gpu text -Pattern $gpuPattern
        $null = Test-Field $file $section '$.realcugan' threads text -Pattern $threadPattern
        $null = Test-Field $file $section '$.realcugan' tta bool
    }
    if (Test-Field $file $Config '$' ui object) {
        $section = $Config.ui
        foreach ($key in 'window_width', 'window_height') { $null = Test-Field $file $section '$.ui' $key int -Min 1 }
        $null = Test-Field $file $section '$.ui' fail_policy text -Allowed @('continue', 'stop')
        $null = Test-Field $file $section '$.ui' auto_output bool
        if ((Test-Field $file $section '$.ui' output_dir string) -and $section.output_dir) {
            Add-Issue $file '$.ui.output_dir' 'legacy_output_dir' '在 GUI 中保存设置可将输出目录迁移到 config.local.json。' warning
        }
    }
}

function Test-LocalConfig([string]$File, $Config) {
    $activeValid = Test-Field $File $Config '$' active_instance text -Required
    if (Test-Field $File $Config '$' ui object) {
        $null = Test-Field $File $Config.ui '$.ui' output_dir string
    }
    if (-not (Test-Field $File $Config '$' instances array -Required)) { return }
    if ($Config.instances.Count -eq 0) {
        Add-Issue $File '$.instances' 'invalid_value' '至少提供一个实例。'
    }
    $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $Config.instances.Count; $i++) {
        $at = '$.instances[' + $i + ']'
        $instance = $Config.instances[$i]
        if (-not (Test-ValueType $instance 'object')) {
            Add-Issue $File $at 'invalid_type' '实例必须是对象。'
            continue
        }
        if ((Test-Field $File $instance $at name text -Required) -and -not $names.Add($instance.name)) {
            Add-Issue $File "$at.name" 'duplicate_instance' '实例名重复。'
        }
        $null = Test-Field $File $instance $at mode text -Required -Allowed @('connect', 'managed')
        $null = Test-Field $File $instance $at api_url http -Required
        foreach ($key in 'install_dir', 'python_path', 'startup_script', 'startup_args', 'gpu_hint') {
            $null = Test-Field $File $instance $at $key string
        }
        $null = Test-Field $File $instance $at auto_connect bool
        if ($instance.mode -eq 'managed' -and [string]::IsNullOrWhiteSpace($instance.install_dir)) {
            Add-Issue $File "$at.install_dir" 'missing_install_dir' 'managed 模式需要本机安装目录。'
        }
    }
    if ($activeValid -and -not $names.Contains($Config.active_instance)) {
        Add-Issue $File '$.active_instance' 'unknown_instance' '找不到指定的活动实例。'
    }
}

function Test-VersionConfig($Config) {
    $file = 'versions.json'
    foreach ($engine in 'realesrgan_ncnn', 'anime4kcpp', 'magpie', 'realcugan') {
        if (-not (Test-Field $file $Config '$' $engine object -Required)) { continue }
        $release = $Config[$engine]
        $at = '$.' + $engine
        $null = Test-Field $file $release $at strategy text -Allowed @('fixed', 'latest')
        $null = Test-Field $file $release $at version text -Required
        $null = Test-Field $file $release $at sha256 text -Required -Pattern '\A[0-9a-fA-F]{64}\z'
        $latest = [string]$release.strategy -eq 'latest'
        $null = Test-Field $file $release $at url https -Required:(-not $latest)
        $null = Test-Field $file $release $at archive text -Required:(-not $latest) -Pattern '\A[\w.-]+\.zip\z'
        $null = Test-Field $file $release $at repository text -Required:$latest -Pattern '\A[\w.-]+/[\w.-]+\z'
        $null = Test-Field $file $release $at asset_pattern text -Required:$latest
        $null = Test-Field $file $release $at include_prerelease bool
    }
}

function Test-MagpieEffects([string]$File, $Effects, [string]$At) {
    if ($Effects -isnot [array] -or $Effects.Count -eq 0) {
        Add-Issue $File $At 'invalid_effects' 'effects 必须是非空数组。'
        return
    }
    for ($i = 0; $i -lt $Effects.Count; $i++) {
        $effect = $Effects[$i]
        $field = "$At[$i]"
        if (-not (Test-ValueType $effect 'object')) {
            Add-Issue $File $field 'invalid_type' '效果必须是对象。'
            continue
        }
        $null = Test-Field $File $effect $field name text -Required
        $null = Test-Field $File $effect $field scalingType int -Min 0 -Max 3
        if (Test-Field $File $effect $field scale object) {
            foreach ($axis in 'x', 'y') {
                if ((Test-Field $File $effect.scale "$field.scale" $axis float -Required) -and $effect.scale[$axis] -le 0) {
                    Add-Issue $File "$field.scale.$axis" 'invalid_value' '缩放倍率必须大于 0。'
                }
            }
        }
        if (Test-Field $File $effect $field parameters object) {
            foreach ($entry in $effect.parameters.GetEnumerator()) {
                if (-not (Test-ValueType $entry.Value 'float')) {
                    Add-Issue $File "$field.parameters.$($entry.Key)" 'invalid_type' '效果参数必须为有限数值。'
                }
            }
        }
    }
}

function Test-MagpieModes($Config) {
    $file = 'magpie_modes.json'
    $null = Test-Field $file $Config '$' version int -Required -Min 1
    if (Test-Field $file $Config '$' tierOrder array) {
        for ($i = 0; $i -lt $Config.tierOrder.Count; $i++) {
            if (-not (Test-ValueType $Config.tierOrder[$i] 'text')) {
                Add-Issue $file ('$.tierOrder[' + $i + ']') 'invalid_type' '档位名称必须为非空字符串。'
            }
        }
    }
    if (-not (Test-Field $file $Config '$' scalingModes array -Required)) { return }
    if ($Config.scalingModes.Count -eq 0) { Add-Issue $file '$.scalingModes' 'invalid_value' '至少提供一个缩放模式。' }
    $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $Config.scalingModes.Count; $i++) {
        $mode = $Config.scalingModes[$i]
        $at = '$.scalingModes[' + $i + ']'
        if (-not (Test-ValueType $mode 'object')) {
            Add-Issue $file $at 'invalid_type' '缩放模式必须是对象。'
            continue
        }
        if ((Test-Field $file $mode $at name text -Required) -and -not $names.Add($mode.name)) {
            Add-Issue $file "$at.name" 'duplicate_mode' '缩放模式名称重复。'
        }
        $sources = @(('autoFamily', 'effects', 'tiers') | Where-Object { $mode.Contains($_) })
        if ($sources.Count -ne 1) { Add-Issue $file $at 'invalid_mode' '模式必须且只能定义 autoFamily、effects 或 tiers 之一。' }
        $null = Test-Field $file $mode $at autoFamily text
        $defaultValid = Test-Field $file $mode $at defaultTier text -Required:($mode.Contains('tiers'))
        if ($mode.Contains('effects')) { Test-MagpieEffects $file $mode.effects "$at.effects" }
        if (Test-Field $file $mode $at tiers object) {
            if ($defaultValid -and -not $mode.tiers.Contains($mode.defaultTier)) {
                Add-Issue $file "$at.defaultTier" 'unknown_tier' '默认档位未在 tiers 中定义。'
            }
            foreach ($tier in $mode.tiers.GetEnumerator()) {
                $field = "$at.tiers.$($tier.Key)"
                if (Test-ValueType $tier.Value 'object') {
                    Test-MagpieEffects $file $tier.Value.effects "$field.effects"
                } else {
                    Add-Issue $file $field 'invalid_type' '档位必须是对象。'
                }
            }
        }
    }
}

function Resolve-WorkflowReference([string]$File, [string]$Field, [string]$Reference, [switch]$Map) {
    try {
        $portable = $Reference.Replace('\', '/')
        if ([IO.Path]::IsPathRooted($portable) -or $portable.Contains(':')) { throw 'rooted path' }
        $fullPath = [IO.Path]::GetFullPath($portable, $PSScriptRoot)
        $relative = [IO.Path]::GetRelativePath($PSScriptRoot, $fullPath).Replace('\', '/')
        if (-not $relative.StartsWith('workflows/', [StringComparison]::Ordinal) -or
            $relative -notlike '*.json' -or ($relative -like '*.map.json') -ne $Map.IsPresent) { throw 'invalid workflow path' }
        return $relative
    } catch {
        $suffix = if ($Map) { '*.map.json' } else { '模板 *.json' }
        Add-Issue $File $Field 'invalid_reference' "引用必须为 workflows/ 下的相对路径，指向 $suffix 文件。"
    }
}

function Test-WorkflowTemplate([string]$File, $Template) {
    if ($Template.Count -eq 0) { Add-Issue $File '$' 'empty_workflow' '模板必须包含 ComfyUI API 节点。' }
    foreach ($node in $Template.GetEnumerator()) {
        $at = '$.' + $node.Key
        if (-not (Test-ValueType $node.Value 'object')) {
            Add-Issue $File $at 'invalid_node' '节点必须是包含 class_type 和 inputs 的 API 对象。'
            continue
        }
        $null = Test-Field $File $node.Value $at class_type text -Required
        if (-not (Test-Field $File $node.Value $at inputs object -Required)) { continue }
        foreach ($entry in $node.Value.inputs.GetEnumerator()) {
            $value = $entry.Value
            # The API represents a link as [node-id, output-slot].
            if ($value -is [array] -and $value.Count -eq 2 -and $value[0] -is [string] -and
                ((Test-ValueType $value[1] 'int') -or $Template.Contains($value[0]))) {
                if (-not $Template.Contains($value[0]) -or -not (Test-ValueType $value[1] 'int') -or $value[1] -lt 0) {
                    Add-Issue $File "$at.inputs.$($entry.Key)" 'invalid_link' '连线必须指向已有节点及非负输出索引。'
                }
            }
        }
    }
}

function Resolve-MappedNode([string]$File, [string]$At, $Template, $Selector) {
    $id = $null
    $class = $null
    $titleRegex = $null
    if (Test-ValueType $Selector 'text') {
        if ($Template.Contains($Selector)) { return $Selector }
        $class = $Selector
    } elseif (Test-ValueType $Selector 'object') {
        foreach ($key in 'node_id', 'class_type', 'title_pattern') {
            if ($Selector.Contains($key) -and -not (Test-Field $File $Selector $At $key text)) { return }
        }
        $id = $Selector.node_id
        $class = $Selector.class_type
        if ($Selector.title_pattern) {
            try { $titleRegex = [regex]::new($Selector.title_pattern, 'IgnoreCase', [TimeSpan]::FromMilliseconds(250)) }
            catch {
                Add-Issue $File "$At.title_pattern" 'invalid_regex' '标题匹配表达式无效。'
                return
            }
        }
        if (-not ($id -or $class -or $titleRegex)) {
            Add-Issue $File $At 'invalid_selector' '至少指定 node_id、class_type 或 title_pattern。'
            return
        }
    } else {
        Add-Issue $File $At 'invalid_selector' '节点选择器必须是非空字符串或对象。'
        return
    }

    try {
        $candidates = @(foreach ($node in $Template.GetEnumerator()) {
            if ($id -and $node.Key -ne $id) { continue }
            if ($class -and $node.Value.class_type -ne $class) { continue }
            if ($titleRegex -and -not $titleRegex.IsMatch([string]$node.Value._meta.title)) { continue }
            $node.Key
        })
    } catch {
        Add-Issue $File "$At.title_pattern" 'invalid_regex' '标题匹配无法完成。'
        return
    }
    if ($candidates.Count -eq 0) {
        Add-Issue $File $At 'unresolved_node' '在对应模板中找不到匹配的节点。'
        return
    }
    if ($candidates.Count -gt 1) {
        Add-Issue $File $At 'ambiguous_node' '匹配到多个节点。请使用 node_id 或细化标题规则。' warning
    }
    return $candidates[0]
}

function Test-WorkflowPair([string]$TemplateFile, [string]$MapFile) {
    $pairKey = "$TemplateFile|$MapFile"
    if ($workflowPairs.ContainsKey($pairKey)) { return }
    $workflowPairs[$pairKey] = $true
    $newTemplate = -not $documents.ContainsKey($TemplateFile)
    $template = Read-ConfigObject $TemplateFile
    $map = Read-ConfigObject $MapFile
    if ($null -ne $template -and $newTemplate) { Test-WorkflowTemplate $TemplateFile $template }
    if ($null -eq $template -or $null -eq $map) { return }
    foreach ($name in 'input_image', 'output_node', 'parameters') {
        if (-not $map.Contains($name)) { Add-Issue $MapFile ('$.' + $name) 'required_field' '缺少必填字段。' }
    }
    foreach ($name in 'input_image', 'output_node') {
        if (-not $map.Contains($name)) { continue }
        $at = '$.' + $name
        $selector = $map[$name]
        $nodeId = Resolve-MappedNode $MapFile $at $template $selector
        if (-not $nodeId) { continue }
        $nodeInputs = $template[$nodeId].inputs
        if ($name -eq 'input_image') {
            $field = 'image'
            if ($selector -is [System.Collections.IDictionary] -and $selector.Contains('input')) {
                if (-not (Test-Field $MapFile $selector $at input text)) { continue }
                $field = $selector.input
            }
            if ($nodeInputs -isnot [System.Collections.IDictionary] -or -not (Test-ValueType $nodeInputs[$field] 'string')) {
                Add-Issue $MapFile $at 'invalid_input' "模板 $TemplateFile 的节点 $nodeId 缺少字符串图像输入 $field。"
            }
        } elseif ($template[$nodeId].class_type -in 'SaveImage', 'PreviewImage' -and
            ($nodeInputs -isnot [System.Collections.IDictionary] -or -not $nodeInputs.Contains('images'))) {
            Add-Issue $MapFile $at 'invalid_output' "模板 $TemplateFile 的节点 $nodeId 缺少 images 输入。"
        }
    }
    if (-not (Test-Field $MapFile $map '$' parameters object)) { return }
    foreach ($parameter in $map.parameters.GetEnumerator()) {
        $at = '$.parameters.' + $parameter.Key
        $spec = $parameter.Value
        $field = $parameter.Key
        $type = 'string'
        if ($spec -is [System.Collections.IDictionary]) {
            if ($spec.Contains('input')) {
                if (-not (Test-Field $MapFile $spec $at input text)) { continue }
                $field = $spec.input
            }
            if ($spec.Contains('type')) {
                if (-not (Test-Field $MapFile $spec $at type text -Allowed @('string', 'int', 'float', 'bool'))) { continue }
                $type = $spec.type
            }
        }
        $nodeId = Resolve-MappedNode $MapFile $at $template $spec
        if (-not $nodeId) { continue }
        $nodeInputs = $template[$nodeId].inputs
        if ($nodeInputs -isnot [System.Collections.IDictionary] -or -not $nodeInputs.Contains($field)) {
            Add-Issue $MapFile $at 'missing_input' "模板 $TemplateFile 的节点 $nodeId 缺少输入 $field。"
        } elseif (-not (Test-ValueType $nodeInputs[$field] $type)) {
            Add-Issue $MapFile $at 'input_type_mismatch' "模板 $TemplateFile 的节点 $nodeId 输入 $field 与映射类型 $type 不一致。"
        }
    }
}

function Test-WorkflowPreset([string]$File, $Preset) {
    $null = Test-Field $File $Preset '$' name text -Required
    foreach ($key in 'description', 'category') { $null = Test-Field $File $Preset '$' $key string }
    $workflow = if (Test-Field $File $Preset '$' workflow text -Required) {
        Resolve-WorkflowReference $File '$.workflow' $Preset.workflow
    }
    $mapPath = if (Test-Field $File $Preset '$' workflow_map text -Required) {
        Resolve-WorkflowReference $File '$.workflow_map' $Preset.workflow_map -Map
    }
    if ($workflow -and $mapPath) { Test-WorkflowPair $workflow $mapPath }
    else {
        if ($workflow) {
            $newTemplate = -not $documents.ContainsKey($workflow)
            $template = Read-ConfigObject $workflow
            if ($null -ne $template -and $newTemplate) { Test-WorkflowTemplate $workflow $template }
        }
        if ($mapPath) { $null = Read-ConfigObject $mapPath }
    }

    if (-not (Test-Field $File $Preset '$' defaults object)) { return }
    if (-not $mapPath -or $documents[$mapPath].parameters -isnot [System.Collections.IDictionary]) { return }
    $parameters = $documents[$mapPath].parameters
    foreach ($entry in $Preset.defaults.GetEnumerator()) {
        $field = '$.defaults.' + $entry.Key
        if (-not $parameters.Contains($entry.Key)) {
            Add-Issue $File $field 'unmapped_default' '默认参数在映射中未定义，运行时会忽略它。' warning
            continue
        }
        $type = $parameters[$entry.Key].type ?? 'string'
        if ($type -in 'string', 'int', 'float', 'bool' -and -not (Test-ValueType $entry.Value $type)) {
            Add-Issue $File $field 'default_type_mismatch' "预设默认值与映射类型 $type 不一致。"
        }
    }
}

$config = Read-ConfigObject 'config.json'
if ($null -ne $config) { Test-SharedConfig $config }
$localFile = if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'config.local.json')) { 'config.local.json' }
             else { 'config.local.example.json' }
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot $localFile)) {
    $localConfig = Read-ConfigObject $localFile
    if ($null -ne $localConfig) { Test-LocalConfig $localFile $localConfig }
}
$versions = Read-ConfigObject 'versions.json'
if ($null -ne $versions) { Test-VersionConfig $versions }
$modes = Read-ConfigObject 'magpie_modes.json'
if ($null -ne $modes) { Test-MagpieModes $modes }

$workflowRoot = Join-Path $PSScriptRoot 'workflows'
$presetDir = Join-Path $workflowRoot 'presets'
$presetFiles = @(Get-ChildItem -LiteralPath $presetDir -File -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)
if ($presetFiles.Count -eq 0) {
    Add-Issue 'workflows/presets' '$' 'missing_presets' '未找到内置预设 JSON 文件。'
}
foreach ($folder in Get-ChildItem -LiteralPath $workflowRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name) {
    foreach ($mapFile in Get-ChildItem -LiteralPath $folder.FullName -File -Filter '*.map.json' | Sort-Object Name) {
        $relative = "workflows/$($folder.Name)/$($mapFile.Name)"
        Test-WorkflowPair ($relative -replace '\.map\.json$', '.json') $relative
    }
}
foreach ($presetFile in $presetFiles) {
    $relative = "workflows/presets/$($presetFile.Name)"
    $preset = Read-ConfigObject $relative
    if ($null -ne $preset) { Test-WorkflowPreset $relative $preset }
}

$errorCount = @($issues | Where-Object Severity -eq 'error').Count
$warningCount = $issues.Count - $errorCount
$exitCode = if ($errorCount) { 1 } elseif ($Strict -and $warningCount) { 2 } else { 0 }
if ($Json -or $JsonOut) {
    $jsonText = [ordered]@{
        valid = ($exitCode -eq 0)
        strict = $Strict.IsPresent
        errorCount = $errorCount
        warningCount = $warningCount
        filesChecked = @($documents.Keys | Sort-Object)
        issues = $issues.ToArray()
    } | ConvertTo-Json -Depth 6
}

if ($Json) {
    $jsonText
} else {
    foreach ($issue in $issues) {
        '[{0}] {1} {2} ({3}) {4}' -f $issue.severity, $issue.file, $issue.field, $issue.code, $issue.message
    }
    "检查 $($documents.Count) 个 JSON 文件，错误 $errorCount 项，警告 $warningCount 项。"
}

if ($MdOut) {
    try {
        $provider = $null
        $drive = $null
        $reportPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MdOut, [ref]$provider, [ref]$drive)
        if ($provider.Name -ne 'FileSystem') { throw '报告路径必须位于文件系统中。' }

        $status = if ($exitCode -eq 0) { '通过' } else { '未通过' }
        $report = @(
            '# 套件配置检查'
            ''
            "**结果：** $status"
            "检查 $($documents.Count) 个 JSON 文件，错误 $errorCount 项，警告 $warningCount 项。"
            if ($Strict) { '严格模式下，警告也会导致检查失败。' }
            ''
            foreach ($issue in $issues) {
                '- **{0}** `{1}` `{2}` (`{3}`) {4}' -f $issue.severity, $issue.file, $issue.field, $issue.code, $issue.message
            }
        )
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($reportPath))
        [IO.File]::WriteAllLines($reportPath, [string[]]$report, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Verbose "无法写入 Markdown 报告 '$MdOut'：$($_.Exception.Message)"
    }
}

if ($CsvOut) {
    try {
        $csvPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CsvOut)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($csvPath))
        if ($issues.Count -eq 0) {
            '"severity","file","field","code","message"' | Set-Content -LiteralPath $csvPath -Encoding utf8NoBOM -ErrorAction Stop
        } else {
            $issues | Select-Object severity, file, field, code, message |
                Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8NoBOM -ErrorAction Stop
        }
    } catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
    }
}

if ($JsonOut) {
    try {
        $jsonPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonOut)
        $jsonDirectory = [IO.Path]::GetDirectoryName($jsonPath)
        if ($jsonDirectory) {
            [void][IO.Directory]::CreateDirectory($jsonDirectory)
        }
        [IO.File]::WriteAllText($jsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
    } catch {
        Write-Verbose "无法写入 JSON 报告 '$JsonOut'：$($_.Exception.Message)"
    }
}

exit $exitCode
