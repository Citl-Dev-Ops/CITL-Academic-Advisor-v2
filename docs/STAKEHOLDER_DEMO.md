# Stakeholder Demo Runbook

## One-command launch

From repo root in PowerShell:

Windows:
`powershell -ExecutionPolicy Bypass -File .\scripts\Run-StakeholderDemo.ps1`

Ubuntu:
`bash ./scripts/run_desktop_gui.sh`

This starts:
- FastAPI planner backend on `http://127.0.0.1:8765`
- standalone desktop app window (embedded webview, no browser tab)

## Demo flow

1. Open **Stakeholder View** (default landing page).
2. Click `Refresh State` to show current indexed totals.
3. Click `Refresh Live Catalog` to pull current quarter offerings + delta.
4. Click `Run Policy QA` to surface hard-block/approval-policy conflicts.
5. Move to **Planner** tab for transcript import and quarter-by-quarter plan generation.

## If launch fails

- Run installer first:
  `powershell -ExecutionPolicy Bypass -File .\scripts\Install-CITLAdvisor.ps1`
- Check API health:
  `Invoke-RestMethod "http://127.0.0.1:8765/health"`
- Verify Node is installed:
  `npm --version`
