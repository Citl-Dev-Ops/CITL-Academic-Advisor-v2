param(
  [int]$Port = 8765,
  [switch]$RebuildUI,
  [switch]$Debug
)

& (Join-Path $PSScriptRoot "Run-StakeholderDemo.ps1") -Port $Port -RebuildUI:$RebuildUI -Debug:$Debug
