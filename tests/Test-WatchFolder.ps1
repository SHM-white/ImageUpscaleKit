$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\WatchFolder.ps1')

function Assert($Cond, [string]$Msg) {
    if (-not $Cond) { throw "Assertion failed: $Msg" }
}

$tmp = Join-Path $root ('temp/watch-test-' + [guid]::NewGuid().ToString('N'))
try {
    $watchDir = Join-Path $tmp 'in'
    $outputDir = Join-Path $tmp 'out'
    $statePath = Join-Path $watchDir '.watch-state.json'
    [void][System.IO.Directory]::CreateDirectory($watchDir)
    foreach ($name in 'a.png', 'b.JPG', 'upload.tmp', 'upload.part', '~temp.png', 'notes.txt') {
        [System.IO.File]::WriteAllText((Join-Path $watchDir $name), $name)
    }

    $candidates = @(Get-IUKWatchCandidateFiles -WatchDir $watchDir)
    Assert ($candidates.Count -eq 2) 'Expected only two image candidates'
    Assert ($candidates[0].Name -ceq 'a.png' -and $candidates[1].Name -ceq 'b.JPG') 'Expected PNG and JPG in path order'

    $processorCalls = [System.Collections.Generic.List[string]]::new()
    $processor = {
        param($sourcePath, $outputPath, $scale)

        $processorCalls.Add($sourcePath)
        [System.IO.File]::WriteAllText($outputPath, "Scaled by $scale")
    }
    $passParams = @{
        WatchDir = $watchDir
        OutputDir = $outputDir
        StabilityWaitMs = 0
        Processor = $processor
    }

    $dryRun = Invoke-IUKWatchPass @passParams -DryRun
    Assert ($dryRun.DryRun -and $dryRun.Processed.Count -eq 2) 'Dry run should report both planned images'
    Assert ($dryRun.Processed[0].output_path -eq (Join-Path $outputDir 'a_x2.png')) 'Dry run should show the planned output path'
    Assert ($processorCalls.Count -eq 0) 'Dry run should leave the processor uncalled'
    Assert (-not (Test-Path -LiteralPath $statePath)) 'Dry run created state'
    Assert (-not (Test-Path -LiteralPath $outputDir)) 'Dry run created the output directory'

    $first = Invoke-IUKWatchPass @passParams
    Assert ($first.Processed.Count -eq 2 -and $first.Failed.Count -eq 0) 'First pass should process both images'
    Assert ($processorCalls.Count -eq 2) 'First pass should call the processor twice'
    Assert (Test-Path -LiteralPath $statePath -PathType Leaf) 'First pass should create state'
    $stateJson = Get-Content -LiteralPath $statePath -Raw
    $state = ConvertFrom-Json -InputObject $stateJson -AsHashtable
    Assert ($state.Count -eq 2 -and $state.ContainsKey('a.png') -and $state.ContainsKey('b.jpg')) 'State should have normalized keys for both images'
    $remaining = @(Get-IUKWatchCandidateFiles -WatchDir $watchDir -ProcessedMap $state)
    Assert ($remaining.Count -eq 0) 'Candidate discovery should filter matching fingerprints'

    $second = Invoke-IUKWatchPass @passParams
    Assert ($second.Processed.Count -eq 0 -and $second.Skipped.Count -eq 2) 'Second pass should skip both unchanged images'
    Assert ($processorCalls.Count -eq 2) 'Second pass should leave both images unprocessed'
    Assert ((Get-Content -LiteralPath $statePath -Raw) -ceq $stateJson) 'Second pass should preserve state'

    $changedPath = Join-Path $watchDir 'a.png'
    [System.IO.File]::AppendAllText($changedPath, 'updated')
    $third = Invoke-IUKWatchPass @passParams
    $collisionPath = Join-Path $outputDir 'a_x2_1.png'
    Assert ($third.Processed.Count -eq 1 -and $third.Skipped.Count -eq 1 -and $third.Failed.Count -eq 0) 'Third pass should process only the changed image'
    Assert ($processorCalls.Count -eq 3 -and $processorCalls[2] -eq $changedPath) 'Only the changed file should reach the processor again'
    Assert ($third.Processed[0].output_path -eq $collisionPath) 'Expected a collision-safe _1 output path'
    Assert (Test-Path -LiteralPath $collisionPath -PathType Leaf) 'Collision-safe output file is missing'
    Assert (Test-Path -LiteralPath (Join-Path $outputDir 'a_x2.png') -PathType Leaf) 'Original output file is missing'

    $failureWatchDir = Join-Path $tmp 'failure-in'
    $failureOutputDir = Join-Path $tmp 'failure-out'
    [void][System.IO.Directory]::CreateDirectory($failureWatchDir)
    foreach ($name in 'bad.png', 'good.png') {
        [System.IO.File]::WriteAllText((Join-Path $failureWatchDir $name), $name)
    }
    $failureCalls = [System.Collections.Generic.List[string]]::new()
    $failureProcessor = {
        param($sourcePath, $outputPath, $scale)

        $name = [System.IO.Path]::GetFileName($sourcePath)
        $failureCalls.Add($name)
        if ($name -eq 'bad.png') { throw 'Simulated processor failure' }
        [System.IO.File]::WriteAllText($outputPath, "Scaled by $scale")
    }
    $failureParams = @{
        WatchDir = $failureWatchDir
        OutputDir = $failureOutputDir
        StabilityWaitMs = 0
        Processor = $failureProcessor
    }
    $partial = Invoke-IUKWatchPass @failureParams
    Assert ($partial.Failed.Count -eq 1 -and $partial.Processed.Count -eq 1) 'A processor failure should leave the other image processable'
    Assert ($partial.Failed[0].source -eq (Join-Path $failureWatchDir 'bad.png')) 'Failure should identify bad.png'
    $failureState = Get-Content -LiteralPath $partial.StatePath -Raw | ConvertFrom-Json -AsHashtable
    Assert ($failureState.Count -eq 1 -and $failureState.ContainsKey('good.png')) 'State should only record good.png'

    $failureCalls.Clear()
    $retry = Invoke-IUKWatchPass @failureParams
    Assert ($retry.Failed.Count -eq 1 -and $retry.Processed.Count -eq 0) 'Retry should report the repeated failure'
    Assert ($failureCalls.Count -eq 1 -and $failureCalls[0] -eq 'bad.png') 'Retry should only call the processor for bad.png'

    $passes = @(Start-IUKWatchFolder @passParams -Once -MaxPasses 2 -IntervalSeconds 0)
    Assert ($passes.Count -eq 1) 'Start-IUKWatchFolder -Once should return exactly one pass'
    Assert ($passes[0].Skipped.Count -eq 2 -and $processorCalls.Count -eq 3) 'The single pass should skip both unchanged images'

    Write-Host 'PASS: WatchFolder discovery, idempotency, reprocess, collision rename, dry-run, and error isolation tests.' -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
