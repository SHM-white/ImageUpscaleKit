#Requires -Version 7.0

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

. (Join-Path $PSScriptRoot '../src/JobManifest.ps1')

function Assert-JobManifest([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$tempDir = Join-Path ([IO.Path]::GetTempPath()) ("iuk-job-manifest-" + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($tempDir)
try {
    $imagePath = Join-Path $tempDir 'fixture.png'
    $png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQyFvwHwAD7gImDxcnMgAAAABJRU5ErkJggg=='
    [IO.File]::WriteAllBytes($imagePath, [Convert]::FromBase64String($png))

    $job = @{
        id = 'fixture'
        input = 'fixture.png'
        output_dir = 'output'
        scale = 2
        vram_gb = 4
        precision = 'fp16'
    }
    $manifestPath = Join-Path $tempDir 'jobs.json'
    $manifest = @{ version = 1; jobs = @($job) }
    $manifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

    $summary = Invoke-IUKJobManifestPlan -ManifestPath $manifestPath -DryRun -WriteChecksumPath 'checksums.json'
    Assert-JobManifest ($summary.Ok -and $summary.DryRun) ($summary.Errors -join [Environment]::NewLine)
    Assert-JobManifest ($summary.JobCount -eq 1 -and $summary.PlannedCount -eq 1 -and $summary.FailedCount -eq 0) 'Expected one planned job.'

    $result = $summary.Results[0]
    $expectedOutput = Join-Path $tempDir 'output'
    Assert-JobManifest ($result.InputPath -eq $imagePath -and $result.OutputDir -eq $expectedOutput) 'Expected manifest-relative paths.'
    Assert-JobManifest (-not (Test-Path -LiteralPath $expectedOutput)) 'Dry run created the output directory.'
    Assert-JobManifest ($result.Dimensions.Width -eq 1 -and $result.Dimensions.Height -eq 1) 'Expected a 1x1 input image.'
    Assert-JobManifest ($result.Plan.Engine -eq 'ncnn' -and $result.Plan.OutputWidth -eq 2 -and
        $result.Plan.OutputHeight -eq 2) 'Expected a scale-2 ncnn plan.'

    $expectedHash = (Get-FileHash -LiteralPath $imagePath -Algorithm SHA256).Hash
    $checksumPath = Join-Path $tempDir 'checksums.json'
    $checksum = Get-Content -LiteralPath $checksumPath -Raw | ConvertFrom-Json
    Assert-JobManifest ($checksum.Version -eq 1 -and $checksum.Algorithm -eq 'SHA256' -and
        $checksum.Files.Count -eq 1) 'Expected one SHA-256 checksum entry.'
    Assert-JobManifest ($result.Sha256 -eq $expectedHash -and $checksum.Files[0].Sha256 -eq $expectedHash -and
        $checksum.Files[0].Path -eq $imagePath) 'Expected the input hash in both the plan and checksum file.'

    $schema = Test-IUKJobManifest -Manifest @{ version = 2; jobs = @() }
    Assert-JobManifest (-not $schema.Ok -and ($schema.Errors -match 'version') -and
        ($schema.Errors -match 'jobs')) 'Expected version and jobs schema errors.'

    $duplicateJob = $job.Clone()
    $duplicateJob.output_dir = 'other-output'
    $duplicate = Test-IUKJobManifest -Manifest @{ version = 1; jobs = @($job, $duplicateJob) } -BaseDir $tempDir
    Assert-JobManifest (-not $duplicate.Ok -and ($duplicate.Errors -match 'duplicate job ID')) 'Expected a duplicate job ID error.'

    $collidingJob = $job.Clone()
    $collidingJob.id = 'collision'
    $collidingJob.output_dir = './other/../output/'
    $collision = Test-IUKJobManifest -Manifest @{ version = 1; jobs = @($job, $collidingJob) } -BaseDir $tempDir
    Assert-JobManifest (-not $collision.Ok -and ($collision.Errors -match 'output path collision')) 'Expected normalized output paths to collide.'

    $badScaleJob = $job.Clone()
    $badScaleJob.scale = 5
    $invalidManifest = @{ version = 1; jobs = @($badScaleJob) }
    $badScale = Test-IUKJobManifest -Manifest $invalidManifest -BaseDir $tempDir
    Assert-JobManifest (-not $badScale.Ok -and ($badScale.Errors -match 'scale')) 'Expected an invalid scale error.'

    $missingJob = $job.Clone()
    $missingJob.id = 'missing'
    $missingJob.input = 'missing.png'
    $missingJob.output_dir = 'missing-output'
    $missingPath = Join-Path $tempDir 'missing-input.json'
    @{ version = 1; jobs = @($job, $missingJob) } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $missingPath -Encoding UTF8
    $missing = Invoke-IUKJobManifestPlan -ManifestPath $missingPath -DryRun
    Assert-JobManifest (-not $missing.Ok -and $missing.JobCount -eq 2 -and
        $missing.PlannedCount -eq 1 -and $missing.FailedCount -eq 1 -and
        ($missing.Errors -match 'Input file not found')) 'Expected a missing input error alongside a successful plan.'

    $invalidPath = Join-Path $tempDir 'invalid.json'
    $invalidManifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $invalidPath -Encoding UTF8
    $runner = Join-Path $PSScriptRoot '../Run-JobManifest.ps1'
    $executableName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    $executable = Join-Path $PSHOME $executableName

    $cliOutput = & $executable -NoLogo -NoProfile -NonInteractive -File $runner -ManifestPath $manifestPath -DryRun -Json
    Assert-JobManifest ($LASTEXITCODE -eq 0) 'Expected CLI exit code 0 for a valid manifest.'
    $cliSummary = ($cliOutput -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-JobManifest ($cliSummary.Ok -and $cliSummary.DryRun -and $cliSummary.PlannedCount -eq 1) 'Expected a successful CLI JSON summary.'

    $cliOutput = & $executable -NoLogo -NoProfile -NonInteractive -File $runner -ManifestPath $invalidPath -DryRun -Json
    Assert-JobManifest ($LASTEXITCODE -eq 1) 'Expected CLI exit code 1 for an invalid manifest.'
    $cliSummary = ($cliOutput -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-JobManifest (-not $cliSummary.Ok -and $cliSummary.DryRun -and
        ($cliSummary.Errors -match 'scale')) 'Expected scale validation errors in the CLI JSON summary.'
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force
}

Write-Output 'PASS: JobManifest validation, planning, checksums, and CLI tests.'
