#Requires -Version 5.1
<#
Phoenix v2.2 - MasterZero distribution publisher (generation 000001)
Creates a harmless, verify-only release and publishes stable.json last.
Run on MASTERZERO. No services, roles, or live Phoenix configuration are changed.
#>
[CmdletBinding()]
param(
    [string]$Root = 'C:\semperfix\MasterZero',
    [int]$Generation = 1
)
$ErrorActionPreference = 'Stop'
if ($Generation -lt 1) { throw 'Generation must be positive.' }
$packageId = 'phoenix-shared'
$generationName = $Generation.ToString('D6')
$releaseRelative = "releases/$packageId/$generationName"
$releaseDir = Join-Path $Root ($releaseRelative.Replace('/', [IO.Path]::DirectorySeparatorChar))
$channelDir = Join-Path $Root 'channels'
$stablePath = Join-Path $channelDir 'stable.json'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$stage = Join-Path ([IO.Path]::GetTempPath()) ('phoenix-publish-' + [guid]::NewGuid().ToString('N'))
$published = $false

function Write-JsonFile([string]$Path, $Value) {
    $text = ConvertTo-Json -InputObject $Value -Depth 16
    [IO.File]::WriteAllText($Path, $text + "`n", $utf8)
    $null = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, $utf8)) -ErrorAction Stop
}
function File-Entry([string]$Base, [string]$Relative, [bool]$Required) {
    $path = Join-Path $Base ($Relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
    $item = Get-Item -LiteralPath $path -ErrorAction Stop
    return [ordered]@{
        path = $Relative
        sha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        size_bytes = [long]$item.Length
        required = $Required
    }
}
try {
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Syncthing root missing: $Root" }
    if (Test-Path -LiteralPath $releaseDir) { throw "Release already exists; immutable generation will not be overwritten: $releaseDir" }
    if (Test-Path -LiteralPath $stablePath) {
        $prior = Get-Content -LiteralPath $stablePath -Raw | ConvertFrom-Json
        if ($prior.package_id -ne $packageId) { throw 'Unexpected stable channel package ID.' }
        if ([long]$prior.generation -ge $Generation) { throw 'Generation must advance beyond the current stable channel.' }
    }
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    $templateDir = New-Item -ItemType Directory -Path (Join-Path $stage 'templates') -Force
    $docsDir = New-Item -ItemType Directory -Path (Join-Path $stage 'docs') -Force

    $meshPolicy = [ordered]@{
        schema_version = '2.2'; policy_id = 'phoenix-mesh-default'; mode = 'observe'
        telemetry = [ordered]@{ canonical_status_required = $true; worker_execution_validation = $true }
        authority = [ordered]@{ automatic_promotion = $false; publisher_handover = $false }
    }
    $distributionPolicy = [ordered]@{
        schema_version = '2.2'; policy_id = 'phoenix-distribution-default'
        publisher = 'MASTERZERO'; receiver_mode = 'verify_only'; automatic_apply = $false
        allow_local_config_overwrite = $false; allow_service_restart = $false
    }
    Write-JsonFile (Join-Path $templateDir 'mesh-policy.json') $meshPolicy
    Write-JsonFile (Join-Path $templateDir 'distribution-policy.json') $distributionPolicy
    [IO.File]::WriteAllText((Join-Path $docsDir 'README.md'), "# Phoenix shared package`n`nGeneration $generationName is a harmless verify-only test release. No automatic application or service changes are authorized.`n", $utf8)

    $files = @(
        (File-Entry $stage 'templates/mesh-policy.json' $true),
        (File-Entry $stage 'templates/distribution-policy.json' $true),
        (File-Entry $stage 'docs/README.md' $false)
    )
    $manifest = [ordered]@{
        schema_version = '2.2'; manifest_type = 'phoenix-distribution'
        package_id = $packageId; generation = $Generation; package_version = '2.2.0'
        publisher = [ordered]@{ node_id = 'MASTERZERO'; publisher_epoch = 1; key_id = $null }
        created_at = (Get-Date).ToUniversalTime().ToString('o')
        compatibility = [ordered]@{
            phoenix_major = 2; minimum_phoenix_version = '2.2.0'
            supported_roles = @('MASTERZERO-ACTIVE','MASTERZERO-DEGRADED','MASTERZERO-RECOVER','SECONDARY-PASSIVE','SECONDARY-ACTIVE','OFFSITE')
        }
        activation = [ordered]@{ mode = 'manual'; automatic_execution = $false; restart_services = $false; overwrite_local_config = $false }
        files = $files
        signature = [ordered]@{ algorithm = $null; key_id = $null; value = $null }
    }
    $manifestPath = Join-Path $stage 'manifest.json'
    Write-JsonFile $manifestPath $manifest
    foreach ($entry in $files) {
        $file = Join-Path $stage ($entry.path.Replace('/', [IO.Path]::DirectorySeparatorChar))
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $entry.sha256 -or (Get-Item -LiteralPath $file).Length -ne $entry.size_bytes) { throw "Staged file mismatch: $($entry.path)" }
    }
    $manifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()

    $releaseParent = Split-Path -Parent $releaseDir
    New-Item -ItemType Directory -Path $releaseParent -Force | Out-Null
    # Copy to a uniquely named directory within the watched volume, then rename into place.
    $incoming = Join-Path $releaseParent ('.incoming-' + [guid]::NewGuid().ToString('N'))
    try {
        Copy-Item -LiteralPath $stage -Destination $incoming -Recurse -ErrorAction Stop
        $actual = (Get-FileHash -LiteralPath (Join-Path $incoming 'manifest.json') -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $manifestHash) { throw 'Copied manifest differs from staged manifest.' }
        foreach ($entry in $files) {
            $candidate = Join-Path $incoming ($entry.path.Replace('/', [IO.Path]::DirectorySeparatorChar))
            if ((Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash.ToLowerInvariant() -ne $entry.sha256) { throw "Copied payload mismatch: $($entry.path)" }
        }
        Move-Item -LiteralPath $incoming -Destination $releaseDir -ErrorAction Stop
        $published = $true
    } finally {
        if (Test-Path -LiteralPath $incoming) { Remove-Item -LiteralPath $incoming -Recurse -Force -ErrorAction SilentlyContinue }
    }

    New-Item -ItemType Directory -Path $channelDir -Force | Out-Null
    $pointer = [ordered]@{
        schema_version = '2.2'; channel = 'stable'; package_id = $packageId
        generation = $Generation; release_path = $releaseRelative
        manifest_sha256 = $manifestHash; publisher_epoch = 1
    }
    $pointerTemp = Join-Path $channelDir ('.stable-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Write-JsonFile $pointerTemp $pointer
        if (Test-Path -LiteralPath $stablePath) {
            $backup = Join-Path $channelDir ('.stable-backup-' + [guid]::NewGuid().ToString('N') + '.json')
            [IO.File]::Replace($pointerTemp, $stablePath, $backup)
            if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force }
        } else {
            [IO.File]::Move($pointerTemp, $stablePath)
        }
    } finally {
        if (Test-Path -LiteralPath $pointerTemp) { Remove-Item -LiteralPath $pointerTemp -Force }
    }
    Write-Host "Published $packageId generation $generationName" -ForegroundColor Green
    Write-Host "Release: $releaseDir"
    Write-Host "Manifest SHA256: $manifestHash"
    Write-Host "Stable pointer: $stablePath"
    Write-Warning 'Unsigned verify-only test package. Do not auto-apply.'
} catch {
    if ($published) { Write-Warning 'Release directory may exist; stable channel may still reference the previous generation.' }
    throw
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
}
