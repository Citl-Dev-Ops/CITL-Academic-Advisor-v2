param(
  [int]$Port = 5173,
  [switch]$OpenBrowser
)

$ErrorActionPreference = "Stop"
$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Write-Host "Developer web runner. For stakeholder desktop GUI use: .\\scripts\\Run-StakeholderDemo.ps1" -ForegroundColor Yellow

if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
  Write-Host "npm is required. Install Node.js LTS first." -ForegroundColor Red
  exit 1
}

$uiCandidates = @("advisor-ui", "ui")
$uiDir = $null
foreach ($candidate in $uiCandidates) {
  $full = Join-Path $ROOT $candidate
  if (Test-Path (Join-Path $full "package.json")) {
    $uiDir = $full
    break
  }
}

if (-not $uiDir) {
  Write-Host "No UI found. Expected package.json in advisor-ui or ui." -ForegroundColor Yellow
  exit 1
}

Write-Host "Launching UI from: $uiDir"
Push-Location $uiDir
try {
  if (-not (Test-Path "node_modules")) {
    Write-Host "Installing UI dependencies..."
    npm ci
  }
  if ($OpenBrowser) {
    Start-Process "http://localhost:$Port" | Out-Null
  }
  npm run dev -- --port $Port
} finally {
  Pop-Location
}
