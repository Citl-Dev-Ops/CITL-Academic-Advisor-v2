# Desktop GUI (Windows + Ubuntu)

## Runtime model

- No Vite dev server needed at runtime.
- The frontend is built once to static files (`advisor-ui/dist`).
- FastAPI serves that static UI and planner APIs.
- `pywebview` opens it inside a desktop app window.

## Run from source

### Windows

1. `powershell -ExecutionPolicy Bypass -File .\scripts\Install-CITLAdvisor.ps1`
2. `powershell -ExecutionPolicy Bypass -File .\scripts\Run-StakeholderDemo.ps1`

### Ubuntu

1. `python3 -m venv venv`
2. `./venv/bin/pip install -r requirements.txt`
3. `bash ./scripts/run_desktop_gui.sh`

## Build distributable desktop binaries

### Windows

`powershell -ExecutionPolicy Bypass -File .\scripts\build_desktop_windows.ps1`

Output:
`.\dist\CITLAcademicAdvisor\CITLAcademicAdvisor.exe`

### Ubuntu

`bash ./scripts/build_desktop_ubuntu.sh`

Output:
`./dist/CITLAcademicAdvisor/CITLAcademicAdvisor`

## Linux dependency note

`pywebview` on Ubuntu requires a web engine backend (usually WebKitGTK).  
If needed:

`sudo apt install python3-gi gir1.2-webkit2-4.1`
