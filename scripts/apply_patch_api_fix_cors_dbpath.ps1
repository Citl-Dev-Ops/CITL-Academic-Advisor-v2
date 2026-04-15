Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot
$ApiApp = Join-Path $Root "api\app.py"
if (!(Test-Path $ApiApp)) { throw "Missing: $ApiApp" }

function Backup-File([string]$Path) {
  $ts = Get-Date -Format "yyyyMMdd_HHmmss"
  Copy-Item $Path "$Path.bak_$ts" -Force
}

Backup-File $ApiApp
$Py = Get-Content $ApiApp -Raw

# 1) Ensure Path import exists (needed for DB_PATH fix)
if ($Py -notmatch '(?m)^\s*from\s+pathlib\s+import\s+Path\s*$') {
  # try to insert after other imports; if none, prepend
  if ($Py -match '(?m)^(import .+|from .+ import .+)\s*$') {
    $Py = $Py -replace '(?m)^(import .+|from .+ import .+)\s*$', '$0' + "`nfrom pathlib import Path"
  } else {
    $Py = "from pathlib import Path`n" + $Py
  }
}

# 2) Fix DB_PATH so it does NOT depend on PROJECT_ROOT ordering.
# Replace any DB_PATH line referencing PROJECT_ROOT with a Path(__file__) based path.
$Py = $Py -replace '(?m)^\s*DB_PATH\s*=\s*PROJECT_ROOT\s*/\s*".*schedule_offerings\.sqlite"\s*$', 'DB_PATH = Path(__file__).resolve().parents[1] / "data" / "baseline" / "schedule_offerings.sqlite"'
$Py = $Py -replace '(?m)^\s*DB_PATH\s*=\s*PROJECT_ROOT\s*/\s*"data"\s*/\s*"baseline"\s*/\s*"schedule_offerings\.sqlite"\s*$', 'DB_PATH = Path(__file__).resolve().parents[1] / "data" / "baseline" / "schedule_offerings.sqlite"'

# If DB_PATH exists but still references PROJECT_ROOT in other spacing forms:
if ($Py -match '(?m)^\s*DB_PATH\s*=\s*PROJECT_ROOT') {
  $Py = [regex]::Replace(
    $Py,
    '(?m)^\s*DB_PATH\s*=\s*PROJECT_ROOT.*schedule_offerings\.sqlite.*$',
    'DB_PATH = Path(__file__).resolve().parents[1] / "data" / "baseline" / "schedule_offerings.sqlite"'
  )
}

# 3) Add CORS middleware so Vite (5173/5174/etc) can call FastAPI
# Ensure CORSMiddleware import
if ($Py -notmatch '(?m)^\s*from\s+fastapi\.middleware\.cors\s+import\s+CORSMiddleware\s*$') {
  # insert after "from fastapi import ..." if present, else prepend
  if ($Py -match '(?m)^\s*from\s+fastapi\s+import\s+.*$') {
    $Py = $Py -replace '(?m)^\s*from\s+fastapi\s+import\s+.*$', '$0' + "`nfrom fastapi.middleware.cors import CORSMiddleware"
  } else {
    $Py = "from fastapi.middleware.cors import CORSMiddleware`n" + $Py
  }
}

# Insert middleware block right after app = FastAPI(...)
if ($Py -notmatch '(?m)app\.add_middleware\(\s*CORSMiddleware') {
  $CorsBlock = @"

# --- CORS (dev) ---
# Allow Vite dev server on any localhost port (5173/5174/etc)
app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r"^http://(localhost|127\.0\.0\.1):\d+$",
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

"@

  if ($Py -match '(?m)^\s*app\s*=\s*FastAPI\([^)]*\)\s*$' -or $Py -match '(?m)^\s*app\s*=\s*FastAPI\(\)\s*$') {
    $Py = [regex]::Replace($Py, '(?m)^\s*app\s*=\s*FastAPI\([^\)]*\)\s*$|^\s*app\s*=\s*FastAPI\(\)\s*$',
      { param($m) $m.Value + $CorsBlock }, 1)
  } else {
    Write-Host "WARNING: Could not find 'app = FastAPI(...)' line to insert CORS. You may need to paste the top of api/app.py."
  }
}

Set-Content -Path $ApiApp -Value $Py -Encoding UTF8
Write-Host "Patched: $ApiApp"
Write-Host "Backup created: $ApiApp.bak_*"
