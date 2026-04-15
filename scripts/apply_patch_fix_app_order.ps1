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
$py = Get-Content $ApiApp -Raw

# Locate app = FastAPI(...)
$appRx = '(?m)^\s*app\s*=\s*FastAPI\([^)]*\)\s*$|^\s*app\s*=\s*FastAPI\(\)\s*$'
$appM = [regex]::Match($py, $appRx)
if (!$appM.Success) { throw "Could not find 'app = FastAPI(...)' in api/app.py" }

# -------- Move CORS middleware block if it appears before app definition --------
# Capture either the comment-led block or just the add_middleware call
$corsRx1 = '(?ms)^\s*#\s*---\s*CORS\s*\(dev\)\s*---\s*\r?\n.*?^\s*\)\s*\r?\n'
$corsRx2 = '(?ms)^\s*app\.add_middleware\(\s*\r?\n.*?^\s*\)\s*\r?\n'

$corsM = [regex]::Match($py, $corsRx1)
if (!$corsM.Success) { $corsM = [regex]::Match($py, $corsRx2) }

if ($corsM.Success) {
  # If CORS block starts before app=FastAPI, move it below app
  if ($corsM.Index -lt $appM.Index) {
    $corsBlock = $corsM.Value
    $py = $py.Remove($corsM.Index, $corsM.Length)

    # Recompute app position after removal
    $appM = [regex]::Match($py, $appRx)

    # Insert after app assignment line
    $lineEnd = $py.IndexOf("`n", $appM.Index)
    if ($lineEnd -lt 0) { $lineEnd = $py.Length }
    $insertAt = [Math]::Min($py.Length, $lineEnd + 1)
    $py = $py.Insert($insertAt, "`n$corsBlock`n")
  }
}

# -------- Move /offerings endpoint block if it appears before app definition --------
$offerRx = '(?ms)^@app\.get\("/offerings"\)\s*\r?\n.*?(?=^@app\.|\Z)'
$offerM = [regex]::Match($py, $offerRx)

# recompute app match in case content changed
$appM = [regex]::Match($py, $appRx)
if (!$appM.Success) { throw "After edits: could not re-find app = FastAPI(...)" }

if ($offerM.Success -and $offerM.Index -lt $appM.Index) {
  $offerBlock = $offerM.Value
  $py = $py.Remove($offerM.Index, $offerM.Length)

  # Insert after CORS block if present, else after app assignment
  $corsAfterRx = '(?ms)app\.add_middleware\(\s*.*?^\s*\)\s*\r?\n'
  $corsAfterM = [regex]::Match($py, $corsAfterRx)

  if ($corsAfterM.Success -and $corsAfterM.Index -gt $appM.Index) {
    $insertAt = $corsAfterM.Index + $corsAfterM.Length
  } else {
    $lineEnd = $py.IndexOf("`n", $appM.Index)
    if ($lineEnd -lt 0) { $lineEnd = $py.Length }
    $insertAt = [Math]::Min($py.Length, $lineEnd + 1)
  }

  $py = $py.Insert($insertAt, "`n$offerBlock`n")
}

Set-Content -Path $ApiApp -Value $py -Encoding UTF8
Write-Host "Patched ordering in: $ApiApp"
Write-Host "Backup created: $ApiApp.bak_*"
