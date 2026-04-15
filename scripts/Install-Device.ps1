param(
  [string]$Python = "python",
  [switch]$InstallNode,
  [switch]$ForceRecreateVenv
)

$ErrorActionPreference = "Stop"

function Say($m){ Write-Host $m }
function Warn($m){ Write-Host $m -ForegroundColor Yellow }
function Die($m){ Write-Host $m -ForegroundColor Red; exit 1 }

# --- Preflight: Python ---
try {
  $pyver = & $Python -c "import sys; print('.'.join(map(str, sys.version_info[:3])))"
} catch {
  Die "Python not found. Install Python 3.11+ and ensure it's on PATH."
}

Say "Python version: $pyver"

# --- Venv ---
if ($ForceRecreateVenv -and (Test-Path ".\venv")) {
  Warn "Removing existing venv..."
  Remove-Item -Recurse -Force ".\venv"
}

if (!(Test-Path ".\venv")) {
  Say "Creating venv..."
  & $Python -m venv .\venv
}

$venvPy  = ".\venv\Scripts\python.exe"
$venvPip = ".\venv\Scripts\pip.exe"

if (!(Test-Path $venvPy)) { Die "Venv python not found at $venvPy" }

Say "Upgrading pip..."
& $venvPy -m pip install --upgrade pip setuptools wheel

# --- Python deps ---
if (Test-Path ".\requirements.txt") {
  Say "Installing requirements.txt..."
  & $venvPip install -r .\requirements.txt
} else {
  Warn "requirements.txt not found. Skipping."
}

# Ensure critical deps (safe to re-install)
Say "Ensuring core deps..."
& $venvPip install `
  fastapi `
  "uvicorn[standard]" `
  python-multipart `
  pywebview `
  pypdf `
  python-dotenv `
  requests

# --- Node deps (optional) ---
if ($InstallNode) {
  # Try likely UI folders in order
  $uiPaths = @(".\advisor-ui", ".\ui", ".")
  $found = $false

  foreach ($p in $uiPaths) {
    if (Test-Path (Join-Path $p "package.json")) {
      $found = $true
      Say "Installing Node deps in: $p"
      Push-Location $p
      npm ci
      Pop-Location
      break
    }
  }

  if (-not $found) {
    Warn "No package.json found in advisor-ui, ui, or root. Skipping Node install."
  }
}

Say ""
Say "DONE."
Say "Run desktop GUI (Windows):"
Say "  powershell -ExecutionPolicy Bypass -File .\scripts\Run-StakeholderDemo.ps1"
Say "Run desktop GUI (Ubuntu):"
Say "  bash ./scripts/run_desktop_gui.sh"
Say ""
Say "Run schedule delta (local PDFs only):"
Say '  .\scripts\Run-ScheduleDelta.ps1 -BaselinePdf ".\RTC-Class-Schedule-Spring-2021.pdf" -CurrentPdf ".\<YOUR_CURRENT>.pdf"'
