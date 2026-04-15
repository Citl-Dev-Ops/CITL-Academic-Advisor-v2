param(
  [string]$TaskName = "AcademicAdvisor-LiveCatalogSync",
  [ValidateSet("Daily", "Weekly")]
  [string]$ScheduleType = "Daily",
  [string]$RunAt = "02:15",
  [string]$DaysOfWeek = "Monday,Wednesday,Friday",
  [string]$ApiBase = "http://127.0.0.1:8000",
  [string]$ProfilesPath = "",
  [string]$OutputPath = "",
  [switch]$Force
)

$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$runner = Join-Path $PSScriptRoot "run_live_catalog_sync.ps1"
if (-not (Test-Path $runner)) {
  throw "Missing runner script: $runner"
}

if (-not $ProfilesPath) {
  $ProfilesPath = Join-Path $repoRoot "snapshots\planner\live_sync_profiles.json"
}
if (-not $OutputPath) {
  $OutputPath = Join-Path $repoRoot "snapshots\planner\live_sync_last_result.json"
}

$timeParts = $RunAt.Split(":")
if ($timeParts.Count -ne 2) {
  throw "RunAt must be HH:mm format (example: 02:15)"
}
[int]$hour = $timeParts[0]
[int]$minute = $timeParts[1]
$startBoundary = (Get-Date).Date.AddHours($hour).AddMinutes($minute)
if ($startBoundary -lt (Get-Date)) {
  $startBoundary = $startBoundary.AddDays(1)
}

$argList = @(
  "-NoProfile",
  "-ExecutionPolicy", "Bypass",
  "-File", "`"$runner`"",
  "-ApiBase", "`"$ApiBase`"",
  "-ProfilesPath", "`"$ProfilesPath`"",
  "-OutputPath", "`"$OutputPath`""
)
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument ($argList -join " ")

if ($ScheduleType -eq "Weekly") {
  $days = $DaysOfWeek.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ }
  if ($days.Count -eq 0) {
    throw "DaysOfWeek must list one or more days when using Weekly schedule."
  }
  $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $days -At $startBoundary
} else {
  $trigger = New-ScheduledTaskTrigger -Daily -At $startBoundary
}

$description = "Runs Academic Advisor live catalog sync via API endpoint /planner/live-catalog/sync"

if ($Force) {
  try {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
  } catch {
    # no-op when not registered
  }
}

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Description $description -Force | Out-Null
Write-Host "Scheduled task registered: $TaskName ($ScheduleType at $RunAt)"
Write-Host "Runner: $runner"
Write-Host "Profiles: $ProfilesPath"
