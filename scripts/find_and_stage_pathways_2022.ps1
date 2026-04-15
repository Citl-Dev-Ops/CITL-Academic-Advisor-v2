$ErrorActionPreference = "Stop"
$repo = (Get-Location).Path
$dest = Join-Path $repo "snapshots\programs\pdf_2022"
New-Item -ItemType Directory -Force -Path $dest | Out-Null
$roots = @()
$roots += "C:\00 HENOSIS CODING PROJECTS\CITL PROJECTS"
$roots += "$env:USERPROFILE\Downloads"
$roots += "$env:USERPROFILE\Documents"
if (Test-Path "$env:USERPROFILE\OneDrive") { $roots += "$env:USERPROFILE\OneDrive" }
$pattern = '2022|pathway|pathways|degree|program|plan|map|catalog|curriculum'
Write-Host "Searching roots:"; $roots | ForEach-Object { Write-Host " - $_" }
Write-Host "Name pattern:" $pattern
Write-Host ""
$found = @()
foreach ($r in $roots) {
  if (!(Test-Path $r)) { continue }
  Write-Host "Scanning: $r"
  Get-ChildItem $r -Recurse -File -Filter *.pdf -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match $pattern } |
    ForEach-Object { $found += $_ }
}
if ($found.Count -eq 0) {
  Write-Host ""
  Write-Warning "No pathway-like PDFs found. Widen roots/pattern in this script."
  exit 0
}
Write-Host ""
Write-Host "Copying into:" $dest
$found | ForEach-Object { Copy-Item $_.FullName -Destination $dest -Force }
Write-Host ""
Write-Host "Staged PDFs:"
Get-ChildItem $dest -File -Filter *.pdf | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
