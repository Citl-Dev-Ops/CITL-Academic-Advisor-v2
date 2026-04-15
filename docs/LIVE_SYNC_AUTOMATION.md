# Live Catalog Sync Automation

## One-time manual run

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\run_live_catalog_sync.ps1 `
  -ApiBase "http://127.0.0.1:8000" `
  -ProfilesPath ".\snapshots\planner\live_sync_profiles.json"
```

If `live_sync_profiles.json` is missing, the script falls back to a default WA270 profile.

## Register scheduled task (Windows)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\register_live_catalog_sync_task.ps1 `
  -TaskName "AcademicAdvisor-LiveCatalogSync" `
  -ScheduleType Daily `
  -RunAt "02:15" `
  -ApiBase "http://127.0.0.1:8000" `
  -ProfilesPath ".\snapshots\planner\live_sync_profiles.json" `
  -Force
```

Weekly example:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\register_live_catalog_sync_task.ps1 `
  -ScheduleType Weekly `
  -DaysOfWeek "Monday,Wednesday,Friday" `
  -RunAt "02:15"
```

## Output artifacts

- Last run response:
  - `snapshots/planner/live_sync_last_result.json`
- Rolling live history:
  - `snapshots/planner/live_catalog_history/live_catalog_*.json`

