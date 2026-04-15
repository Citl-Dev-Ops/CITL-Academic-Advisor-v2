param(
  [string]$ApiBase = "http://127.0.0.1:8000",
  [string]$ProfilesPath = "",
  [int]$TimeoutSeconds = 120,
  [string]$OutputPath = ""
)

$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if (-not $ProfilesPath) {
  $ProfilesPath = Join-Path $repoRoot "snapshots\planner\live_sync_profiles.json"
}
if (-not $OutputPath) {
  $OutputPath = Join-Path $repoRoot "snapshots\planner\live_sync_last_result.json"
}

function Get-DefaultProfiles {
  return @(
    @{
      name = "default-open-current-next"
      institution_code = "WA270"
      term_count = 2
      enrl_stat = "O"
      search_params = @{}
    }
  )
}

$profiles = @()
if (Test-Path $ProfilesPath) {
  try {
    $raw = Get-Content -Path $ProfilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($raw -is [System.Array]) {
      $profiles = @($raw)
    } elseif ($null -ne $raw.profiles) {
      $profiles = @($raw.profiles)
    }
  } catch {
    Write-Warning "Failed to parse profiles file. Falling back to default profile. Error: $($_.Exception.Message)"
  }
}
if ($profiles.Count -eq 0) {
  $profiles = Get-DefaultProfiles
}

$body = @{
  profiles = $profiles
  timeout_seconds = $TimeoutSeconds
} | ConvertTo-Json -Depth 20

$uri = "$ApiBase/planner/live-catalog/sync"
Write-Host "Posting sync request to $uri with $($profiles.Count) profile(s)..."

$response = Invoke-RestMethod -Method Post -Uri $uri -ContentType "application/json" -Body $body
$responseJson = $response | ConvertTo-Json -Depth 30

$outDir = Split-Path -Parent $OutputPath
if (-not (Test-Path $outDir)) {
  New-Item -Path $outDir -ItemType Directory -Force | Out-Null
}
$responseJson | Set-Content -Path $OutputPath -Encoding UTF8

if ($response.ok -eq $true) {
  Write-Host "Live sync succeeded. Rows: $($response.row_count). Output: $OutputPath"
  exit 0
}

Write-Error "Live sync failed. See $OutputPath"
exit 2
