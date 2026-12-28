$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\ConfigValidator.ps1')

function Assert($Cond, [string]$Msg) {
    if (-not $Cond) { throw "Assertion failed: $Msg" }
}

$tmp = Join-Path $root ('temp/cfg-val-test-' + [guid]::NewGuid().ToString('N'))
try {
    $repositoryConfig = Test-IUKConfigFile -Path (Join-Path $root 'config.json')
    Assert ($repositoryConfig.Ok -eq $true -and $repositoryConfig.Errors.Count -eq 0) "Repository config should pass: $($repositoryConfig.Errors -join ' ')"

    $fixture = @{
        engine = 'anime4kcpp'
        output_suffix = '_upscaled'
        ncnn = @{
            backend_path = 'bin/ncnn.exe'
            model_dir = 'models'
            scale = 2
            tile = 0
            threads = '1:2:3'
            format = 'png'
        }
        anime4kcpp = @{
            backend_path = 'bin/ac_cli.exe'
            processor = 'auto'
            device = 0
            existing_output = 'rename'
            batch_size = 1
        }
        magpie = @{
            exe_path = 'bin/Magpie.exe'
            startup_wait_ms = 100
            scale_wait_ms = 100
            screenshot_wait_ms = 100
        }
    }
    $configJson = ConvertTo-Json -InputObject $fixture -Depth 4

    $invalidCases = [ordered]@{
        'engine' = { param($Config) $Config.engine = 'unknown' }
        'output_suffix' = { param($Config) $Config.output_suffix = '../bad' }
        'ncnn.threads' = { param($Config) $Config.ncnn.threads = '1:2' }
        'anime4kcpp.batch_size' = { param($Config) $Config.anime4kcpp.batch_size = 0 }
    }
    foreach ($field in $invalidCases.Keys) {
        $invalidConfig = ConvertFrom-Json -InputObject $configJson -NoEnumerate
        & $invalidCases[$field] $invalidConfig
        $result = Test-IUKConfigObject -Config $invalidConfig
        Assert ($result.Ok -eq $false -and $result.Errors.Count -gt 0) "$field should fail validation"
        Assert ($result.Errors[0] -like "$field *") "The error should identify $field"
    }

    [void][IO.Directory]::CreateDirectory((Join-Path $tmp 'bin'))
    [void][IO.Directory]::CreateDirectory((Join-Path $tmp $fixture.ncnn.model_dir))
    $configPath = Join-Path $tmp 'config.json'

    $missingConfig = Test-IUKConfigFile -Path $configPath
    Assert ($missingConfig.Ok -eq $false -and $missingConfig.Errors.Count -gt 0) 'A missing config file should fail validation'

    [IO.File]::WriteAllText($configPath, '{"engine":')
    $malformed = Test-IUKConfigFile -Path $configPath
    Assert ($malformed.Ok -eq $false -and $malformed.Errors.Count -gt 0) 'Malformed JSON should fail validation'

    [IO.File]::WriteAllText($configPath, $configJson)
    $missingActive = Test-IUKConfigFile -Path $configPath -CheckFiles
    Assert ($missingActive.Ok -eq $false -and $missingActive.Errors.Count -gt 0) 'A missing active backend should fail validation'
    Assert ($missingActive.Errors[0] -like 'anime4kcpp.backend_path *') 'The error should identify the missing anime4kcpp backend'

    [IO.File]::WriteAllText((Join-Path $tmp $fixture.anime4kcpp.backend_path), 'dummy backend')
    $withWarnings = Test-IUKConfigFile -Path $configPath -CheckFiles
    Assert ($withWarnings.Ok -eq $true -and $withWarnings.Errors.Count -eq 0) 'An existing active backend should pass validation'
    Assert ($withWarnings.Warnings.Count -ge 1) 'Missing inactive backends should produce warnings'
    Assert ($withWarnings.Warnings -like 'ncnn.backend_path *') 'Warnings should identify the missing ncnn backend'
    Assert ($withWarnings.Warnings -like 'magpie.exe_path *') 'Warnings should identify the missing Magpie executable'

    # Check the CLI exit codes directly, including the expected failure.
    $PSNativeCommandUseErrorActionPreference = $false
    $validateScript = Join-Path $root 'Validate-Config.ps1'
    $validJson = & pwsh -NoProfile -NonInteractive -File $validateScript -Path $configPath -Json
    Assert ($LASTEXITCODE -eq 0) 'Validate-Config should exit with 0 for a valid config'
    $validResult = ConvertFrom-Json -InputObject ($validJson -join "`n")
    Assert ($validResult.Ok -eq $true -and $validResult.Errors.Count -eq 0) 'Validate-Config JSON should report success'

    $invalidPath = Join-Path $tmp 'invalid-config.json'
    [IO.File]::WriteAllText($invalidPath, '{"engine":"unknown","output_suffix":"_upscaled"}')
    $invalidJson = & pwsh -NoProfile -NonInteractive -File $validateScript -Path $invalidPath -Json
    Assert ($LASTEXITCODE -eq 1) 'Validate-Config should exit with 1 for an invalid config'
    $invalidResult = ConvertFrom-Json -InputObject ($invalidJson -join "`n")
    Assert ($invalidResult.Ok -eq $false -and $invalidResult.Errors.Count -ge 1) 'Validate-Config JSON should report errors'

    $watchScript = Join-Path $root 'Watch-Folder.ps1'
    $watchDir = Join-Path $tmp 'watch'
    $outputDir = Join-Path $tmp 'output'
    [void][IO.Directory]::CreateDirectory($watchDir)
    [void][IO.Directory]::CreateDirectory($outputDir)
    [IO.File]::WriteAllText((Join-Path $watchDir 'sample.png'), 'dry-run fixture')
    $null = & pwsh -NoProfile -NonInteractive -File $watchScript -WatchDir $watchDir -OutputDir $outputDir -Once -DryRun -StabilityWaitMs 0
    Assert ($LASTEXITCODE -eq 0) 'Watch-Folder should exit with 0 after one dry-run pass'
    $outputFiles = @(Get-ChildItem -LiteralPath $outputDir -File -Recurse -Force)
    Assert ($outputFiles.Count -eq 0) 'Watch-Folder should write no output files in dry-run mode'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host 'PASS: ConfigValidator schema, boundary, malformed JSON, file-presence, and CLI tests.' -ForegroundColor Green
