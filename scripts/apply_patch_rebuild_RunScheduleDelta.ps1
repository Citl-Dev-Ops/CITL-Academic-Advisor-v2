Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot
$Target = Join-Path $Root "scripts\Run-ScheduleDelta.ps1"
if (!(Test-Path (Split-Path -Parent $Target))) { throw "Missing scripts folder" }

function Backup-File([string]$Path) {
  if (Test-Path $Path) {
    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    Copy-Item $Path "$Path.bak_$ts" -Force
    Write-Host "Backup created: $Path.bak_$ts"
  }
}

Backup-File $Target

# Canonical, path-safe schedule delta runner.
# It extracts each PDF using tools\extract_pdfs_to_json.py (mode=schedule),
# then computes added/removed course codes and writes data\delta\delta_baseline_vs_current.json
$New = @'
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

param(
  [Parameter(Mandatory=$true)]
  [string]$BaselinePdf,

  [Parameter(Mandatory=$true)]
  [string]$CurrentPdf,

  [string]$OutDir = ".\data\delta"
)

function Resolve-And-ValidatePath([string]$p, [string]$label) {
  if ([string]::IsNullOrWhiteSpace($p)) { throw "$label is empty." }

  # Resolve as PATH (backslash/colon OK); require it exists
  try {
    $rp = (Resolve-Path -LiteralPath $p -ErrorAction Stop).Path
  } catch {
    throw "$label not found: $p"
  }

  $bad = [System.IO.Path]::GetInvalidPathChars()
  if ($rp.IndexOfAny($bad) -ge 0) {
    throw "$label contains invalid PATH characters."
  }
  return $rp
}

# --- Locate repo root (parent of scripts folder) ---
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot  = Split-Path -Parent $ScriptDir

# --- Choose python ---
$Py = Join-Path $RepoRoot "venv\Scripts\python.exe"
if (!(Test-Path $Py)) { $Py = "python" }

$ExtractTool = Join-Path $RepoRoot "tools\extract_pdfs_to_json.py"
if (!(Test-Path $ExtractTool)) { throw "Missing: tools\extract_pdfs_to_json.py" }

# --- Resolve inputs ---
$BaselinePdf = Resolve-And-ValidatePath $BaselinePdf "BaselinePdf"
$CurrentPdf  = Resolve-And-ValidatePath $CurrentPdf  "CurrentPdf"

# --- Output paths ---
$OutDirFull = Join-Path $RepoRoot $OutDir
New-Item -ItemType Directory -Force -Path $OutDirFull | Out-Null

$tmpDir = Join-Path $OutDirFull "tmp_extract"
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

$baseJson = Join-Path $tmpDir "baseline_extract.json"
$curJson  = Join-Path $tmpDir "current_extract.json"
$outJson  = Join-Path $OutDirFull "delta_baseline_vs_current.json"

Write-Host "Extracting baseline -> $baseJson"
& $Py $ExtractTool --mode schedule --in_glob "$BaselinePdf" --out "$baseJson"

Write-Host "Extracting current  -> $curJson"
& $Py $ExtractTool --mode schedule --in_glob "$CurrentPdf" --out "$curJson"

Write-Host "Computing delta -> $outJson"

$DeltaCode = @"
import json, re
from pathlib import Path

base_p = Path(r'''$baseJson''')
cur_p  = Path(r'''$curJson''')
out_p  = Path(r'''$outJson''')

def load_courses(p: Path):
    d = json.loads(p.read_text(encoding="utf-8"))
    courses = set()
    for sched in d.get("schedules", []):
        for e in sched.get("entries", []):
            c = (e.get("course") or "").strip().upper()
            # Normalize: remove non-alphanumerics (ACCT&201 -> ACCT201)
            c = re.sub(r"[^A-Z0-9]", "", c)
            if c:
                courses.add(c)
    return courses

base = load_courses(base_p)
cur  = load_courses(cur_p)

delta = {
  "baseline": Path(r'''$BaselinePdf''').name,
  "current":  Path(r'''$CurrentPdf''').name,
  "added_courses": sorted(list(cur - base)),
  "removed_courses": sorted(list(base - cur)),
}

out_p.write_text(json.dumps(delta, indent=2), encoding="utf-8")
print(f"Wrote {out_p}")
"@

& $Py -c $DeltaCode

Write-Host "DONE. Delta written to: $outJson"
'@

Set-Content -Path $Target -Encoding UTF8 -Value $New
Write-Host "Rebuilt: $Target"
