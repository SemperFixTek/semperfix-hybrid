# Phoenix v2.2 disposable receiver negative tests
# Run on SECONDARY. Never modifies the synchronized MasterZero tree.
[CmdletBinding()]
param(
    [string]$SourceRoot = 'C:\semperfix\MasterZero',
    [string]$Validator = 'C:\semperfix\tools\Test-PhoenixDistributionPackage.ps1',
    [switch]$KeepCopies
)

$ErrorActionPreference = 'Stop'
$workRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('phoenix-distribution-test-' + [guid]::NewGuid().ToString('N'))
$results = @()

function New-TestCopy {
    param([string]$Name)
    $dest = Join-Path $workRoot $Name
    $channelDir = Join-Path $dest 'channels'
    $releaseDir = Join-Path $dest 'releases\phoenix-shared\000001'
    New-Item -ItemType Directory -Path $channelDir, $releaseDir -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'channels\stable.json') -Destination $channelDir -ErrorAction Stop
    $sourceRelease = Join-Path $SourceRoot 'releases\phoenix-shared\000001'
    if (-not (Test-Path -LiteralPath $sourceRelease -PathType Container)) {
        throw "Source release missing: $sourceRelease"
    }
    Get-ChildItem -LiteralPath $sourceRelease -Force | Copy-Item -Destination $releaseDir -Recurse -Force -ErrorAction Stop
    return $dest
}

function Invoke-Case {
    param([string]$Name, [string]$Root, [bool]$ShouldPass)
    Write-Host "`n=== $Name ==="
    # The validator is invoked in a separate PowerShell process to capture exit codes reliably.
    $shell = (Get-Process -Id $PID).Path
    & $shell -NoProfile -NonInteractive -File $Validator -Root $Root -MinimumGeneration 1
    $actualExit = $LASTEXITCODE
    $ok = if ($ShouldPass) { $actualExit -eq 0 } else { $actualExit -ne 0 }
    $label = if ($ok) { 'PASS' } else { 'FAIL' }
    Write-Host "$label : $Name (validator exit $actualExit)"
    return [pscustomobject]@{ Case = $Name; Expected = $(if ($ShouldPass) {'accept'} else {'reject'}); ExitCode = $actualExit; Result = $label }
}

try {
    if (-not (Test-Path -LiteralPath $Validator -PathType Leaf)) { throw "Validator not found: $Validator" }
    if (-not (Test-Path -LiteralPath (Join-Path $SourceRoot 'channels\stable.json') -PathType Leaf)) { throw 'Source stable.json missing' }
    New-Item -ItemType Directory -Path $workRoot -Force | Out-Null

    $baseline = New-TestCopy 'baseline'
    $results += Invoke-Case 'Baseline unchanged' $baseline $true
    if ($results[-1].Result -ne 'PASS') { throw 'Baseline failed; negative tests are not meaningful.' }

    $missing = New-TestCopy 'missing-file'
    $missingTarget = Join-Path $missing 'releases\phoenix-shared\000001\templates\mesh-policy.json'
    if (-not (Test-Path -LiteralPath $missingTarget -PathType Leaf)) { throw 'Missing-file test target was not copied' }
    Remove-Item -LiteralPath $missingTarget -Force
    $results += Invoke-Case 'Missing payload' $missing $false

    $corrupt = New-TestCopy 'corrupted-file'
    $corruptTarget = Join-Path $corrupt 'releases\phoenix-shared\000001\templates\distribution-policy.json'
    if (-not (Test-Path -LiteralPath $corruptTarget -PathType Leaf)) { throw 'Corruption test target was not copied' }
    Add-Content -LiteralPath $corruptTarget -Value 'DISPOSABLE_TEST_CORRUPTION'
    $results += Invoke-Case 'Corrupted payload' $corrupt $false

<<<<<<< HEAD
    # Change exactly one byte, preserving the file size. This isolates SHA-256 validation.
    $sameSize = New-TestCopy 'same-size-corruption'
    $sameTarget = Join-Path $sameSize 'releases\phoenix-shared\000001\templates\distribution-policy.json'
    if (-not (Test-Path -LiteralPath $sameTarget -PathType Leaf)) { throw 'Same-size test target was not copied' }
    $bytes = [System.IO.File]::ReadAllBytes($sameTarget)
    if ($bytes.Length -eq 0) { throw 'Cannot corrupt an empty payload' }
    $beforeLength = $bytes.Length
    $beforeHash = (Get-FileHash -LiteralPath $sameTarget -Algorithm SHA256).Hash
    # Toggle one bit in the final byte; never changes the byte count.
    $bytes[$bytes.Length - 1] = $bytes[$bytes.Length - 1] -bxor 1
    [System.IO.File]::WriteAllBytes($sameTarget, $bytes)
    $afterLength = (Get-Item -LiteralPath $sameTarget).Length
    $afterHash = (Get-FileHash -LiteralPath $sameTarget -Algorithm SHA256).Hash
    if ($afterLength -ne $beforeLength -or $afterHash -eq $beforeHash) {
        throw 'Same-size corruption preconditions failed'
    }
    Write-Host "Same-size check: $beforeLength bytes before and after; SHA-256 changed."
    $results += Invoke-Case 'Same-size corruption' $sameSize $false

    Write-Host "`n=== SUMMARY ==="
    $results | Format-Table -AutoSize
    if (@($results | Where-Object Result -eq 'FAIL').Count -gt 0) { throw 'One or more tests did not behave as expected.' }
    Write-Host 'ALL FOUR TEST CASES PASSED.' -ForegroundColor Green
=======
    Write-Host "`n=== SUMMARY ==="
    $results | Format-Table -AutoSize
    if (@($results | Where-Object Result -eq 'FAIL').Count -gt 0) { throw 'One or more tests did not behave as expected.' }
    Write-Host 'ALL THREE TEST CASES PASSED.' -ForegroundColor Green
>>>>>>> cd46ddee63ea5cf7dde2c32f5e376835a5c42a20
}
finally {
    if ($KeepCopies) {
        Write-Host "Disposable copies retained at: $workRoot"
    } elseif (Test-Path -LiteralPath $workRoot) {
        Remove-Item -LiteralPath $workRoot -Recurse -Force
        Write-Host 'Disposable test copies removed.'
    }
}
