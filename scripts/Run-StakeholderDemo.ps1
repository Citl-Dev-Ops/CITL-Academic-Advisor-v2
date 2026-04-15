param(
  [int]$Port = 8765,
  [switch]$RebuildUI,
  [switch]$Debug
)

$ErrorActionPreference = "Stop"
$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$VenvPython = Join-Path $ROOT "venv\Scripts\python.exe"
$UiDir = Join-Path $ROOT "advisor-ui"
$UiDistIndex = Join-Path $UiDir "dist\index.html"

if (-not (Test-Path $VenvPython)) {
  Write-Host "Python venv missing. Run .\scripts\Install-CITLAdvisor.ps1 first." -ForegroundColor Red
  exit 1
}
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
  Write-Host "npm is required. Install Node.js LTS first." -ForegroundColor Red
  exit 1
}
if (-not (Test-Path (Join-Path $UiDir "package.json"))) {
  Write-Host "advisor-ui package.json not found at $UiDir" -ForegroundColor Red
  exit 1
}

Push-Location $UiDir
try {
  if (-not (Test-Path "node_modules")) {
    Write-Host "Installing UI dependencies..."
    npm ci
  }
  if ($RebuildUI -or -not (Test-Path $UiDistIndex)) {
    Write-Host "Building static GUI bundle (no Vite runtime needed)..."
    npm run build
  }
} finally {
  Pop-Location
}

Write-Host "Launching desktop GUI on local API port $Port..."
$args = @("$ROOT\desktop\gui_app.py", "--port", "$Port")
if ($Debug) { $args += "--debug" }
& $VenvPython @args
