#Requires -Version 5.1
<#
Phoenix Distribution v2.2 - read-only receiver validator
Checks stable pointer, manifest, payload hashes and safety flags.
Does not apply configuration, change roles, or write any files.
#>
[CmdletBinding()]
param(
    [string]$Root = 'C:\semperfix\MasterZero',
    [long]$MinimumGeneration = 1
)
$ErrorActionPreference = 'Stop'
function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Read-Json([string]$Path) {
    Assert-That (Test-Path -LiteralPath $Path -PathType Leaf) "Missing JSON: $Path"
    $raw = [IO.File]::ReadAllText($Path)
    return ConvertFrom-Json -InputObject $raw -ErrorAction Stop
}
function Assert-SafeFile([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    Assert-That (-not [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) "Reparse point prohibited: $Path"
    Assert-That (-not $item.PSIsContainer) "Expected file, found directory: $Path"
}
try {
    Assert-That (Test-Path -LiteralPath $Root -PathType Container) "Missing distribution root: $Root"
    $stablePath = Join-Path $Root 'channels\stable.json'
    Assert-SafeFile $stablePath
    $stable = Read-Json $stablePath
    Assert-That ($stable.schema_version -ceq '2.2') 'Unsupported channel schema'
    Assert-That ($stable.channel -ceq 'stable') 'Unexpected channel'
    Assert-That ($stable.package_id -ceq 'phoenix-shared') 'Unexpected package ID'
    Assert-That ($stable.generation -is [ValueType] -and [long]$stable.generation -ge $MinimumGeneration) 'Invalid or rolled-back generation'
    $generation = [long]$stable.generation
    $relative = 'releases/phoenix-shared/{0:D6}' -f $generation
    Assert-That ($stable.release_path -ceq $relative) 'Unsafe or unexpected release path'
    Assert-That ([long]$stable.publisher_epoch -eq 1) 'Unexpected publisher epoch'
    Assert-That ([string]$stable.manifest_sha256 -cmatch '^[0-9a-fA-F]{64}$') 'Invalid manifest digest'
    $release = Join-Path $Root ($relative.Replace('/', '\'))
    $rootItem = Get-Item -LiteralPath $release -Force -ErrorAction Stop
    Assert-That (-not [bool]($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Release directory is a reparse point'
    $manifestPath = Join-Path $release 'manifest.json'
    Assert-SafeFile $manifestPath
    $actualManifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
    Assert-That ($actualManifestHash -ieq $stable.manifest_sha256) 'Manifest SHA-256 mismatch'
    $manifest = Read-Json $manifestPath
    Assert-That ($manifest.schema_version -ceq '2.2' -and $manifest.manifest_type -ceq 'phoenix-distribution') 'Invalid manifest schema/type'
    Assert-That ($manifest.package_id -ceq 'phoenix-shared' -and [long]$manifest.generation -eq $generation) 'Manifest identity/generation mismatch'
    Assert-That ($manifest.publisher.node_id -ceq 'MASTERZERO' -and [long]$manifest.publisher.publisher_epoch -eq 1) 'Unexpected publisher metadata'
    Assert-That ($manifest.activation.mode -ceq 'manual' -and $manifest.activation.automatic_execution -ceq $false -and $manifest.activation.restart_services -ceq $false -and $manifest.activation.overwrite_local_config -ceq $false) 'Unsafe activation settings'
    Assert-That ($null -eq $manifest.signature.value) 'Unexpected signature format; verification not implemented'
    $entries = @($manifest.files)
    Assert-That ($entries.Count -gt 0 -and $entries.Count -le 1000) 'Invalid file count'
    $seen = @{}
    foreach ($entry in $entries) {
        $relativeFile = [string]$entry.path
        Assert-That ($relativeFile -cmatch '^(templates|docs)/[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*\.[A-Za-z0-9_-]+$') "Unsafe relative path: $relativeFile"
        Assert-That (-not $seen.ContainsKey($relativeFile)) "Duplicate path: $relativeFile"
        $seen[$relativeFile] = $true
        Assert-That ([string]$entry.sha256 -cmatch '^[0-9a-fA-F]{64}$') "Invalid SHA-256 field: $relativeFile"
        Assert-That ($entry.size_bytes -is [ValueType] -and [long]$entry.size_bytes -ge 0) "Invalid size: $relativeFile"
        $parts = $relativeFile.Split('/')
        $path = $release
        foreach ($part in $parts) {
            $path = Join-Path $path $part
            $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            Assert-That (-not [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) "Reparse point prohibited: $path"
        }
        Assert-SafeFile $path
        $actualSize = (Get-Item -LiteralPath $path).Length
        Assert-That ([long]$actualSize -eq [long]$entry.size_bytes) "Size mismatch: $relativeFile"
        $actualHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        Assert-That ($actualHash -ieq $entry.sha256) "Hash mismatch: $relativeFile"
        Write-Host "PASS: $relativeFile" -ForegroundColor Green
    }
    foreach ($required in @('templates/mesh-policy.json','templates/distribution-policy.json','docs/README.md')) {
        Assert-That ($seen.ContainsKey($required)) "Expected file absent from manifest: $required"
    }
    Write-Host "`nPACKAGE VERIFIED: phoenix-shared generation $('{0:D6}' -f $generation)" -ForegroundColor Green
    Write-Host 'Verification only. No configuration changes applied.'
    Write-Warning 'Unsigned package: hashes prove consistency, not publisher authenticity.'
    exit 0
} catch {
    Write-Error "PACKAGE REJECTED: $($_.Exception.Message)" -ErrorAction Continue
    exit 1
}
