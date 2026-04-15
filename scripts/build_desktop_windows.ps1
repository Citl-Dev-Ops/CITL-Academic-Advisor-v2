param(
  [switch]$Clean
)

$ErrorActionPreference = "Stop"
$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$PY = Join-Path $ROOT "venv\Scripts\python.exe"
$UI_DIR = Join-Path $ROOT "advisor-ui"

if (-not (Test-Path $PY)) {
  Write-Host "Missing venv python. Run .\scripts\Install-CITLAdvisor.ps1 first." -ForegroundColor Red
  exit 1
}
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
  Write-Host "npm is required. Install Node.js LTS first." -ForegroundColor Red
  exit 1
}

Push-Location $UI_DIR
try {
  if (-not (Test-Path "node_modules")) { npm ci }
  npm run build
} finally {
  Pop-Location
}

if ($Clean) {
  Remove-Item -Recurse -Force (Join-Path $ROOT "build") -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force (Join-Path $ROOT "dist") -ErrorAction SilentlyContinue
}

& $PY -m PyInstaller `
  --noconfirm `
  --windowed `
  --name CITLAcademicAdvisor `
  --add-data "advisor-ui/dist;advisor-ui/dist" `
  --add-data "data;data" `
  --add-data "snapshots;snapshots" `
  desktop/gui_app.py

Write-Host ""
Write-Host "Windows desktop build ready at: .\dist\CITLAcademicAdvisor\CITLAcademicAdvisor.exe"
