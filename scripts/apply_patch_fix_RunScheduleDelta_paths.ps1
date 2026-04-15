Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot
$Target = Join-Path $Root "scripts\Run-ScheduleDelta.ps1"
if (!(Test-Path $Target)) { throw "Missing: $Target" }

function Backup-File([string]$Path) {
  $ts = Get-Date -Format "yyyyMMdd_HHmmss"
  Copy-Item $Path "$Path.bak_$ts" -Force
  Write-Host "Backup created: $Path.bak_$ts"
}

Backup-File $Target
$ps1 = Get-Content $Target -Raw

# 1) Remove the *broken* "invalid Windows filename characters" checks that accidentally reject paths like .\file.pdf
#    This targets the specific throw messages you hit.
$ps1 = [regex]::Replace(
  $ps1,
  '(?ms)^\s*if\s*\(\s*\$CurrentPdf\s*-match\s*.*?\)\s*\{\s*throw\s*"(?:CurrentPdf contains invalid Windows filename characters\..*?)"\s*\}\s*\r?\n',
  '',
  1
)
$ps1 = [regex]::Replace(
  $ps1,
  '(?ms)^\s*if\s*\(\s*\$BaselinePdf\s*-match\s*.*?\)\s*\{\s*throw\s*"(?:BaselinePdf contains invalid Windows filename characters\..*?)"\s*\}\s*\r?\n',
  '',
  1
)

# 2) Inject safe path normalization + validation (validate PATH, not filename)
#    Insert right after the param(...) block if present; otherwise prepend.
$inject = @'
function Resolve-And-ValidatePath([string]$p, [string]$label) {
  if ([string]::IsNullOrWhiteSpace($p)) { throw "$label is empty." }

  # allow relative paths; resolve to absolute
  try {
    $rp = (Resolve-Path -LiteralPath $p -ErrorAction Stop).Path
  } catch {
    throw "$label not found: $p"
  }

  # Validate as a PATH (not a filename). Backslashes and colon are valid for paths.
  $bad = [System.IO.Path]::GetInvalidPathChars()
  if ($rp.IndexOfAny($bad) -ge 0) {
    $badList = ($bad | ForEach-Object { if ($_ -eq "`0") {'NUL'} else { $_ } }) -join ''
    throw "$label contains invalid PATH characters. Remove any of: $badList"
  }
  return $rp
}

'@

if ($ps1 -match '(?ms)\bparam\s*\(.*?\)\s*') {
  # insert after param(...) block
  $ps1 = [regex]::Replace(
    $ps1,
    '(?ms)(\bparam\s*\(.*?\)\s*)',
    '$1' + "`r`n" + $inject,
    1
  )
} else {
  $ps1 = $inject + "`r`n" + $ps1
}

# 3) Ensure the script actually uses resolved paths (BaselinePdf/CurrentPdf)
#    Replace any early "Resolve-Path" usage or add if missing.
if ($ps1 -notmatch 'Resolve-And-ValidatePath\(\$BaselinePdf') {
  # best-effort: insert near the top after function injection
  $ps1 = [regex]::Replace(
    $ps1,
    '(?ms)(Resolve-And-ValidatePath.*?\r?\n\r?\n)',
    '$1' + '$BaselinePdf = Resolve-And-ValidatePath $BaselinePdf "BaselinePdf"' + "`r`n" +
           '$CurrentPdf  = Resolve-And-ValidatePath $CurrentPdf  "CurrentPdf"' + "`r`n`r`n",
    1
  )
}

Set-Content -Path $Target -Value $ps1 -Encoding UTF8
Write-Host "Patched: $Target"
