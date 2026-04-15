param([switch]$SkipOllama)

$ErrorActionPreference = "Stop"
$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

function Need($cmd, $hint) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    Write-Host ""
    Write-Host "MISSING: $cmd"
    Write-Host "Fix: $hint"
    exit 1
  }
}

Need python "Install Python 3.11+ and ensure it's on PATH"
Need npm "Install Node.js LTS (includes npm) and ensure it's on PATH"

Write-Host "Repo: $ROOT"

# Python venv
if (-not (Test-Path (Join-Path $ROOT "venv\Scripts\Activate.ps1"))) {
  Write-Host "Creating venv..."
  python -m venv (Join-Path $ROOT "venv")
}

Write-Host "Activating venv..."
& (Join-Path $ROOT "venv\Scripts\Activate.ps1")

Write-Host "Installing Python requirements..."
python -m pip install --upgrade pip
python -m pip install -r (Join-Path $ROOT "requirements.txt")
python -m pip install pywebview uvicorn fastapi python-multipart

# UI deps
Push-Location (Join-Path $ROOT "advisor-ui")
if (-not (Test-Path ".\node_modules")) {
  Write-Host "Installing UI npm packages..."
  npm install
} else {
  Write-Host "UI node_modules already present."
}
Write-Host "Building static GUI bundle..."
npm run build
Pop-Location

if (-not $SkipOllama) {
  if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) {
    Write-Host ""
    Write-Host "NOTE: Ollama not found (chat will not work)."
    Write-Host "Install via: winget install -e --id Ollama.Ollama"
  }
}

Write-Host ""
Write-Host "DONE. Next run:"
Write-Host "  powershell -ExecutionPolicy Bypass -File .\scripts\Run-StakeholderDemo.ps1"
