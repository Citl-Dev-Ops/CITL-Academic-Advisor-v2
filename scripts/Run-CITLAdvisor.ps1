param(
  [int]$Port = 8765,
  [switch]$RebuildUI,
  [switch]$Debug
)

# Canonical launcher now opens the standalone desktop GUI (no browser/Vite runtime required).
& (Join-Path $PSScriptRoot "Run-StakeholderDemo.ps1") -Port $Port -RebuildUI:$RebuildUI -Debug:$Debug
