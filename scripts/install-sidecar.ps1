$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$pluginSrc = Join-Path $repoRoot 'plugin'
$pluginDest = Join-Path $env:USERPROFILE '.gemini\config\plugins\sauma'
$legacySidecarDir = Join-Path $env:USERPROFILE '.gemini\config\sidecars\sauma-bridge'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

if (Test-Path $legacySidecarDir) {
    Remove-Item -Recurse -Force $legacySidecarDir
    Write-Host "Removed legacy global sidecar directory: $legacySidecarDir" -ForegroundColor Yellow
}

$assetsDest = Join-Path $pluginDest 'assets'
$skillDest = Join-Path $pluginDest 'skills\sauma'
$sidecarDest = Join-Path $pluginDest 'sidecars\sauma-bridge'

New-Item -ItemType Directory -Force -Path $assetsDest, $skillDest, $sidecarDest | Out-Null

# Copy manifest, README, skill (all UTF-8 without BOM)
Write-Utf8NoBom -Path (Join-Path $pluginDest 'plugin.json') -Content (Get-Content -Raw -Encoding UTF8 (Join-Path $pluginSrc 'plugin.json'))
Write-Utf8NoBom -Path (Join-Path $pluginDest 'README.md') -Content (Get-Content -Raw -Encoding UTF8 (Join-Path $pluginSrc 'README.md'))
Write-Utf8NoBom -Path (Join-Path $skillDest 'SKILL.md') -Content (Get-Content -Raw -Encoding UTF8 (Join-Path $pluginSrc 'skills\sauma\SKILL.md'))

# Copy logo asset
$logoSrc = Join-Path $repoRoot 'assets\icon.png'
if (Test-Path $logoSrc) {
    Copy-Item -Force $logoSrc (Join-Path $assetsDest 'logo.png')
}

# Write sidecar.json with resolved absolute repo paths (UTF-8 without BOM)
$sidecarObj = [ordered]@{
    display_name   = 'Sauma Bridge'
    description    = 'Local HTTP/SSE + Claude, Grok Bot (live + disk) & Copilot ACP bridge on port 8787 for Sauma iOS.'
    command        = 'node'
    args           = @(
        (Join-Path $repoRoot 'server\src\index.mjs'),
        '--no-qr'
    )
    env            = [ordered]@{
        SAUMA_DATA_DIR = (Join-Path $repoRoot 'data')
    }
    restart_policy = 'always'
}
$sidecarJson = ($sidecarObj | ConvertTo-Json -Depth 4) + "`n"
Write-Utf8NoBom -Path (Join-Path $sidecarDest 'sidecar.json') -Content $sidecarJson

Write-Host "Installed Sauma plugin sidecar to: $pluginDest" -ForegroundColor Green
Write-Host ""
Write-Host "Next steps:"
Write-Host "  1. Open Antigravity Desktop -> Plugins -> Installed -> Sauma."
Write-Host "  2. Sauma Bridge runs automatically on port 8787 with --as-user bubble sync."
Write-Host "  3. Visit http://127.0.0.1:8787 on this PC to view the pairing QR code."
Write-Host "  4. Auth token & fingerprint remain in: $(Join-Path $repoRoot 'data\bridge-config.json')"
