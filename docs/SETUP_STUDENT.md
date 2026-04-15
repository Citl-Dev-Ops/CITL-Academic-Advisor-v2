# Academic Advisor - Student/Stakeholder Setup

## 1) Open PowerShell in repo root
Example:
`C:\00 HENOSIS CODING PROJECTS\CITL PROJECTS\2026 ACADEMIC ADVISOR`

## 2) Allow scripts for this shell only
`Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force`

## 3) Install runtime dependencies (one-time)
`powershell -ExecutionPolicy Bypass -File .\scripts\Install-CITLAdvisor.ps1`

## 4) Run standalone desktop GUI (Windows)
`powershell -ExecutionPolicy Bypass -File .\scripts\Run-StakeholderDemo.ps1`

This launches:
- embedded desktop app window (not browser tab)
- local API inside the app at `http://127.0.0.1:8765`

The GUI opens to **Stakeholder View** by default and includes:
- readiness KPIs
- live catalog sync status and deltas
- policy QA status
- launch path into transcript-based planning

## 5) Run standalone desktop GUI (Ubuntu)
`bash ./scripts/run_desktop_gui.sh`

## 6) Optional: API health check
`Invoke-RestMethod -Uri "http://127.0.0.1:8765/health"`

## 7) Optional: export schedule CSV
Open a second shell in repo root and run:
`.\venv\Scripts\python.exe .\scripts\export_schedule_csv.py`
