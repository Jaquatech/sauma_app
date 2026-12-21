$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$source = Join-Path $repoRoot 'sidecar\sidecar.json'
$destDir = Join-Path $env:USERPROFILE '.gemini\config\sidecars\antigravity-iphone-bridge'
$dest = Join-Path $destDir 'sidecar.json'

if (-not (Test-Path $source)) {
    throw "Source sidecar manifest not found: $source"
}

$manifest = Get-Content $source -Raw | ConvertFrom-Json
$manifest.args = @((Join-Path $repoRoot 'server\src\index.mjs'))

New-Item -ItemType Directory -Force -Path $destDir | Out-Null
$manifest | ConvertTo-Json -Depth 4 | Set-Content -Path $dest -Encoding UTF8

Write-Host "Installed sidecar manifest to: $dest" -ForegroundColor Green
Write-Host ""
Write-Host "Next steps:"
Write-Host "  1. Open the Antigravity Desktop App."
Write-Host "  2. Go to Automations and enable 'Antigravity iPhone Bridge'."
Write-Host "  3. Antigravity will start and supervise the bridge automatically."
Write-Host "  4. Your auth token & pairing URI will be saved in:"
Write-Host "     $(Join-Path $repoRoot 'data\bridge-config.json')"
