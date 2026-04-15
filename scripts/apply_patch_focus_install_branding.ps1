param(
  [switch]$Force
)

$ErrorActionPreference = "Stop"

function Get-RepoRoot {
  $here = Split-Path -Parent $PSScriptRoot
  return (Resolve-Path $here).Path
}

function Backup-File([string]$Path, [string]$Stamp) {
  if (Test-Path $Path) {
    $bak = "$Path.bak_$Stamp"
    Copy-Item -Force $Path $bak
    Write-Host "Backup created: $bak"
  }
}

function Write-TextFileUtf8([string]$Path, [string]$Content) {
  $dir = Split-Path -Parent $Path
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  Set-Content -Path $Path -Value $Content -Encoding UTF8
}

function Patch-ReactInputsRemoveKey([string]$Root, [string]$Stamp) {
  $patterns = @("*.tsx","*.ts","*.jsx","*.js")
  $files = Get-ChildItem -Path $Root -Recurse -File -Include $patterns -ErrorAction SilentlyContinue

  if (-not $files) { return }

  $opt = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase `
       -bor [System.Text.RegularExpressions.RegexOptions]::Singleline

  $changed = 0

  foreach ($f in $files) {
    $txt = Get-Content $f.FullName -Raw

    # 1) Remove key={...} on input/textarea/select (causes remount => focus loss)
    $new = [regex]::Replace(
      $txt,
      '(<(?:input|textarea|select)\b[^>]*?)\s+key\s*=\s*\{[^}]*\}',
      '$1',
      $opt
    )

    # 2) Remove key="..." on input/textarea/select
    $new = [regex]::Replace(
      $new,
      '(<(?:input|textarea|select)\b[^>]*?)\s+key\s*=\s*"[^"]*"',
      '$1',
      $opt
    )

    if ($new -ne $txt) {
      Backup-File $f.FullName $Stamp
      Set-Content -Path $f.FullName -Value $new -Encoding UTF8
      $changed++
    }
  }

  Write-Host "Patched focus-loss candidates (removed dynamic key=... on inputs): $changed file(s)"
}

function Patch-BrandingAndScrub([string]$RepoRoot, [string]$Stamp) {
  # Replace app title string(s) + scrub any obvious personal-name strings used in samples
  $targets = @()
  $targets += Get-ChildItem -Path (Join-Path $RepoRoot "advisor-ui") -Recurse -File -Include "*.tsx","*.ts","*.jsx","*.js","*.md","*.json","*.css" -ErrorAction SilentlyContinue
  $targets += Get-ChildItem -Path (Join-Path $RepoRoot "ui")        -Recurse -File -Include "*.tsx","*.ts","*.jsx","*.js","*.md","*.json","*.css" -ErrorAction SilentlyContinue
  $targets += Get-ChildItem -Path $RepoRoot -File -Include "*.md" -ErrorAction SilentlyContinue

  $targets = $targets | Sort-Object -Unique -Property FullName

  foreach ($f in $targets) {
    $txt = Get-Content $f.FullName -Raw

    $new = $txt

    # Branding: "2026 Academic Advisor" => "CITL Academic Advisor"
    $new = $new -replace '2026\s+Academic\s+Advisor', 'CITL Academic Advisor'

    # Optional: if there are other variants
    $new = $new -replace 'RTC\s+Academic\s+Advisor', 'CITL Academic Advisor'

    # Scrub sample identities: normalize to "Test Student"
    # (Add more patterns as you discover them, but keep them generic.)
    $new = $new -replace '\bDoc_M\b', 'Test_Student'
    $new = $new -replace '\bDoc\s+M\b', 'Test Student'

    if ($new -ne $txt) {
      Backup-File $f.FullName $Stamp
      Set-Content -Path $f.FullName -Value $new -Encoding UTF8
    }
  }

  # Rename any "degree progress" pdf to a neutral sample name
  $pdfs = Get-ChildItem -Path $RepoRoot -File -Filter "*.pdf" -ErrorAction SilentlyContinue
  foreach ($p in $pdfs) {
    if ($p.Name -match '(?i)degree\s+progress') {
      $dst = Join-Path $RepoRoot "sample_degree_progress.pdf"
      if ($p.FullName -ne $dst) {
        Backup-File $p.FullName $Stamp
        Move-Item -Force $p.FullName $dst
        Write-Host "Renamed sample PDF to: $dst"
      }
    }
  }
}

function Write-InstallerAndRunner([string]$RepoRoot, [string]$Stamp) {

  $installPs1 = @'
param(
  [switch]$SkipNode,
  [switch]$SkipPython
)
$ErrorActionPreference="Stop"

$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $ROOT

Write-Host "== CITL Academic Advisor Installer =="

# --- Python / venv ---
if (-not $SkipPython) {
  if (-not (Test-Path ".\venv\Scripts\python.exe")) {
    Write-Host "[Python] Creating venv..."
    python -m venv venv
  }

  Write-Host "[Python] Upgrading pip..."
  & .\venv\Scripts\python.exe -m pip install --upgrade pip

  if (Test-Path ".\requirements.txt") {
    Write-Host "[Python] Installing requirements.txt..."
    & .\venv\Scripts\python.exe -m pip install -r .\requirements.txt
  } else {
    Write-Host "[Python] requirements.txt not found; installing minimal runtime deps..."
    & .\venv\Scripts\python.exe -m pip install fastapi uvicorn requests pydantic
  }
}

# --- Node / UI ---
if (-not $SkipNode) {
  if (Test-Path ".\advisor-ui\package.json") {
    Write-Host "[Node] Installing advisor-ui deps..."
    Push-Location .\advisor-ui
    if (Test-Path ".\package-lock.json") { npm ci } else { npm install }
    Pop-Location
  }

  if (Test-Path ".\ui\package.json") {
    Write-Host "[Node] Installing ui deps..."
    Push-Location .\ui
    if (Test-Path ".\package-lock.json") { npm ci } else { npm install }
    Pop-Location
  }
}

Write-Host "DONE. Next: run .\scripts\Run-All.ps1"
'@

  $runAll = @'
param(
  [int]$ApiPort = 8000,
  [int]$UiPort  = 5173
)

$ErrorActionPreference="Stop"

$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $ROOT

function Start-Api {
  $cmd = @"
Set-Location '$ROOT'
& .\venv\Scripts\python.exe -m uvicorn api.app:app --reload --port $ApiPort
"@
  Start-Process powershell -WorkingDirectory $ROOT -ArgumentList "-NoExit","-Command",$cmd | Out-Null
}

function Start-Ui([string]$dir) {
  $cmd = @"
Set-Location '$ROOT\$dir'
npm run dev -- --port $UiPort
"@
  Start-Process powershell -WorkingDirectory (Join-Path $ROOT $dir) -ArgumentList "-NoExit","-Command",$cmd | Out-Null
}

Write-Host "Starting API (port $ApiPort)..."
Start-Api
Start-Sleep -Seconds 2

if (Test-Path ".\advisor-ui\package.json") {
  Write-Host "Starting advisor-ui (port $UiPort)..."
  Start-Ui "advisor-ui"
} elseif (Test-Path ".\ui\package.json") {
  Write-Host "Starting ui (port $UiPort)..."
  Start-Ui "ui"
} else {
  throw "No UI folder found (advisor-ui or ui)."
}

# Give Vite a moment then open browser
Start-Sleep -Seconds 3
Start-Process "http://localhost:$UiPort"
Write-Host "Opened: http://localhost:$UiPort"
Write-Host "API expected at: http://127.0.0.1:$ApiPort"
'@

  $runme = @'
# One-command bootstrap for engineers
$ErrorActionPreference="Stop"

Write-Host "== CITL Academic Advisor: RUNME =="

powershell -ExecutionPolicy Bypass -File .\scripts\Install-CITLAdvisor.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\Run-All.ps1
'@

  Write-TextFileUtf8 (Join-Path $RepoRoot "scripts\Install-CITLAdvisor.ps1") $installPs1
  Write-TextFileUtf8 (Join-Path $RepoRoot "scripts\Run-All.ps1") $runAll
  Write-TextFileUtf8 (Join-Path $RepoRoot "RUNME.ps1") $runme

  Write-Host "Wrote installer + runner:"
  Write-Host " - scripts\Install-CITLAdvisor.ps1"
  Write-Host " - scripts\Run-All.ps1"
  Write-Host " - RUNME.ps1"
}

function Restore-RunScheduleDelta([string]$RepoRoot, [string]$Stamp) {
  $path = Join-Path $RepoRoot "scripts\Run-ScheduleDelta.ps1"
  Backup-File $path $Stamp

  $content = @'
param(
  [Parameter(Mandatory=$true)][string]$BaselinePdf,
  [Parameter(Mandatory=$true)][string]$CurrentPdf,
  [string]$OutDir = ".\data\delta",
  [string]$PythonExe = ".\venv\Scripts\python.exe"
)

$ErrorActionPreference = "Stop"

function Assert-File([string]$p) {
  if (-not (Test-Path $p)) { throw "File not found: $p" }
  if ([IO.Path]::GetExtension($p).ToLowerInvariant() -ne ".pdf") { throw "Not a PDF: $p" }
}

Assert-File $BaselinePdf
Assert-File $CurrentPdf

if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }

$baselineJson = Join-Path $OutDir "baseline_extracted.json"
$currentJson  = Join-Path $OutDir "current_extracted.json"
$outDelta     = Join-Path $OutDir "delta_baseline_vs_current.json"

Write-Host "Extract baseline => $baselineJson"
& $PythonExe ".\tools\schedule_extract.py" --in "$BaselinePdf" --out "$baselineJson"

Write-Host "Extract current  => $currentJson"
& $PythonExe ".\tools\schedule_extract.py" --in "$CurrentPdf" --out "$currentJson"

Write-Host "Compute delta => $outDelta"
& $PythonExe ".\tools\schedule_delta.py" --baseline "$baselineJson" --current "$currentJson" --out "$outDelta"

Write-Host "DONE: $outDelta"
'@

  Write-TextFileUtf8 $path $content
  Write-Host "Restored: scripts\Run-ScheduleDelta.ps1"
}

# ---------------- Main ----------------
$repo = Get-RepoRoot
$stamp = Get-Date -Format "yyyyMMdd_HHmmss"

Write-Host "Repo root: $repo"
Write-Host "Stamp: $stamp"

# 1) Branding + scrub
Patch-BrandingAndScrub $repo $stamp

# 2) Focus-loss fix (remove key= on inputs)
$ui1 = Join-Path $repo "advisor-ui\src"
$ui2 = Join-Path $repo "ui\src"
if (Test-Path $ui1) { Patch-ReactInputsRemoveKey $ui1 $stamp }
if (Test-Path $ui2) { Patch-ReactInputsRemoveKey $ui2 $stamp }

# 3) Installer + runner + RUNME
Write-InstallerAndRunner $repo $stamp

# 4) Restore delta runner script
Restore-RunScheduleDelta $repo $stamp

Write-Host "PATCH COMPLETE."
Write-Host "Next: powershell -ExecutionPolicy Bypass -File .\RUNME.ps1"
