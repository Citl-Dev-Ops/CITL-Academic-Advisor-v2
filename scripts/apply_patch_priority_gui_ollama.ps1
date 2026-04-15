Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot

function Backup-File([string]$Path) {
  if (Test-Path $Path) {
    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    Copy-Item $Path "$Path.bak_$ts" -Force
    Write-Host "Backup: $Path.bak_$ts"
  }
}

# -----------------------------
# 1) UI Branding + PII scrub
# -----------------------------
$uiRoot = Join-Path $RepoRoot "advisor-ui"
if (!(Test-Path $uiRoot)) {
  Write-Warning "advisor-ui not found at: $uiRoot (skipping UI patch)"
} else {
  # Patch index.html title
  $indexHtml = Join-Path $uiRoot "index.html"
  if (Test-Path $indexHtml) {
    Backup-File $indexHtml
    $c = Get-Content $indexHtml -Raw
    $c = $c -replace '2026\s+Academic\s+Advisor', 'CITL Academic Advisor'
    Set-Content -Path $indexHtml -Encoding UTF8 -Value $c
    Write-Host "Patched UI title: advisor-ui\index.html"
  }

  # Patch source strings across src/*
  $src = Join-Path $uiRoot "src"
  if (Test-Path $src) {
    $files = Get-ChildItem $src -Recurse -File -Include *.ts,*.tsx,*.js,*.jsx,*.css,*.html
    foreach ($f in $files) {
      $raw = Get-Content $f.FullName -Raw
      $new = $raw

      # Brand
      $new = $new -replace '2026\s+Academic\s+Advisor', 'CITL Academic Advisor'

      # Scrub sample names in UI only (do NOT touch PDFs)
      $new = $new -replace 'Doc\s+McDowell', 'Test Student'
      $new = $new -replace 'Andrew\s+McDowell', 'Test Student'
      $new = $new -replace '\bMcDowell\b', 'Test Student'

      if ($new -ne $raw) {
        Backup-File $f.FullName
        Set-Content -Path $f.FullName -Encoding UTF8 -Value $new
        Write-Host "Patched UI: $($f.FullName.Substring($RepoRoot.Length+1))"
      }
    }
  }
}

# -----------------------------
# 2) API: rebuild api/app.py to stop hangs + enforce non-stream + timeout
# -----------------------------
$apiApp = Join-Path $RepoRoot "api\app.py"
if (!(Test-Path (Split-Path -Parent $apiApp))) { throw "Missing api folder." }

Backup-File $apiApp

$apiCanonical = @'
from __future__ import annotations

import os
import json
import time
import sqlite3
from pathlib import Path
from typing import Any, Optional, List, Dict

import requests
from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

# ---------- Paths ----------
PROJECT_ROOT = Path(__file__).resolve().parents[1]
BASELINE_DIR = PROJECT_ROOT / "data" / "baseline"
SCHEDULES_JSON = BASELINE_DIR / "schedules_2020_2021.json"
OFFERINGS_DB = BASELINE_DIR / "schedule_offerings.sqlite"

# ---------- Ollama ----------
OLLAMA_HOST = os.getenv("OLLAMA_HOST", "http://127.0.0.1:11434").rstrip("/")
DEFAULT_OLLAMA_MODEL = os.getenv("OLLAMA_MODEL_DEFAULT", "llama3.1:8b")
OLLAMA_TIMEOUT_SECONDS = float(os.getenv("OLLAMA_TIMEOUT_SECONDS", "90"))

# ---------- App ----------
app = FastAPI(title="CITL Academic Advisor API", version="0.1.0")

# CORS: allow local Vite dev + common localhost variants
app.add_middleware(
    CORSMiddleware,
    allow_origins=[
        "http://localhost:5173",
        "http://127.0.0.1:5173",
        "http://localhost:5174",
        "http://127.0.0.1:5174",
        "http://localhost:3000",
        "http://127.0.0.1:3000",
    ],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# ---------- Models ----------
class ChatRequest(BaseModel):
    message: str
    model: Optional[str] = None
    include_offering_context: bool = False
    offering_context: Optional[str] = None  # free text context from UI (optional)

class ChatResponse(BaseModel):
    reply: str
    model: str
    elapsed_ms: int

# ---------- Helpers ----------
def _load_schedules() -> dict:
    if not SCHEDULES_JSON.exists():
        raise HTTPException(404, f"Missing baseline: {SCHEDULES_JSON}")
    return json.loads(SCHEDULES_JSON.read_text(encoding="utf-8"))

def _search_courses(q: str, limit: int) -> list[dict]:
    d = _load_schedules()
    qn = (q or "").strip().lower()
    if not qn:
        return []
    out = []
    for sched in d.get("schedules", []):
        for e in sched.get("entries", []):
            course = (e.get("course") or "")
            title = (e.get("title") or "")
            if qn in course.lower() or qn in title.lower():
                out.append({
                    "course": course,
                    "title": title,
                    "credits": e.get("credits"),
                    "source_pdf": e.get("source_pdf") or sched.get("source_pdf"),
                })
                if len(out) >= limit:
                    return out
    return out

def _query_offerings(q: str, limit: int) -> list[dict]:
    if not OFFERINGS_DB.exists():
        raise HTTPException(404, "schedule_offerings.sqlite not found; build it with tools/build_schedule_offerings_sqlite.py")
    qn = (q or "").strip()
    if not qn:
        return []
    like = f"%{qn}%"
    conn = sqlite3.connect(OFFERINGS_DB)
    conn.row_factory = sqlite3.Row
    cur = conn.cursor()
    cur.execute(
        """
        SELECT term, course_code, title, credits, status, delivery, instructor, source_pdf
        FROM offerings
        WHERE course_code LIKE ? OR title LIKE ? OR raw_context LIKE ?
        LIMIT ?
        """,
        (like, like, like, limit),
    )
    rows = [dict(r) for r in cur.fetchall()]
    conn.close()
    return rows

def _build_prompt(user_msg: str, offering_context: Optional[str]) -> str:
    # Keep prompt bounded so Ollama doesn’t choke
    user_msg = (user_msg or "").strip()
    if not user_msg:
        return "User message was empty."

    # HARD cap: prevents 10+ minute stalls when context explodes
    MAX_CHARS = 12000
    if len(user_msg) > MAX_CHARS:
        user_msg = user_msg[:MAX_CHARS] + "\n[TRUNCATED]"

    sys = (
        "You are the CITL Academic Advisor for Renton Technical College.\n"
        "Use the provided schedule offerings context when present.\n"
        "If asked about a specific program's required courses and you lack the official pathway requirements, "
        "say what you can infer and recommend checking official pathway documents.\n"
        "Be concise and actionable.\n"
    )

    ctx = ""
    if offering_context:
        offering_context = offering_context.strip()
        if len(offering_context) > MAX_CHARS:
            offering_context = offering_context[:MAX_CHARS] + "\n[TRUNCATED]"
        ctx = f"\n\nOFFERING CONTEXT:\n{offering_context}\n"

    return f"{sys}{ctx}\n\nUSER:\n{user_msg}\n\nASSISTANT:"

# ---------- Routes ----------
@app.get("/health")
def health() -> dict:
    return {
        "ok": True,
        "api": "CITL Academic Advisor API",
        "schedules_json_exists": SCHEDULES_JSON.exists(),
        "offerings_db_exists": OFFERINGS_DB.exists(),
        "ollama_host": OLLAMA_HOST,
        "default_model": DEFAULT_OLLAMA_MODEL,
    }

@app.get("/baseline/{name}")
def get_baseline(name: str) -> dict:
    p = (BASELINE_DIR / name).with_suffix(".json")
    if not p.exists():
        raise HTTPException(404, f"Missing baseline file: {p.name}")
    return json.loads(p.read_text(encoding="utf-8"))

@app.get("/courses")
def courses(q: str = "", limit: int = 50) -> dict:
    results = _search_courses(q, limit)
    return {"query": q, "count": len(results), "results": results}

@app.get("/offerings")
def offerings(q: str = "", limit: int = 50) -> dict:
    results = _query_offerings(q, limit)
    return {"query": q, "count": len(results), "results": results}

@app.get("/ollama/tags")
def ollama_tags() -> dict:
    # small timeout – used for UI dropdown or debugging
    try:
        r = requests.get(f"{OLLAMA_HOST}/api/tags", timeout=5)
        r.raise_for_status()
        return r.json()
    except Exception as e:
        raise HTTPException(502, f"Ollama tags failed: {e}")

@app.post("/chat", response_model=ChatResponse)
def chat(req: ChatRequest) -> ChatResponse:
    model = (req.model or DEFAULT_OLLAMA_MODEL).strip() or DEFAULT_OLLAMA_MODEL
    prompt = _build_prompt(req.message, req.offering_context if req.include_offering_context else None)

    t0 = time.time()
    try:
        # IMPORTANT: stream MUST be False or the UI may sit "Sending..." forever.
        r = requests.post(
            f"{OLLAMA_HOST}/api/generate",
            json={"model": model, "prompt": prompt, "stream": False},
            timeout=OLLAMA_TIMEOUT_SECONDS,
        )
        r.raise_for_status()
        data = r.json()
        reply = (data.get("response") or "").strip()
        elapsed_ms = int((time.time() - t0) * 1000)
        return ChatResponse(reply=reply, model=model, elapsed_ms=elapsed_ms)
    except requests.Timeout:
        raise HTTPException(504, f"Ollama timed out after {OLLAMA_TIMEOUT_SECONDS}s (model={model})")
    except requests.RequestException as e:
        raise HTTPException(502, f"Ollama call failed (model={model}): {e}")
'@

Path(  # noqa
    api_app_path := str(PROJECT_ROOT / "api" / "app.py")
)
'@ | Out-Null

# Write canonical app.py
Set-Content -Path $apiApp -Encoding UTF8 -Value $apiCanonical
Write-Host "Rebuilt API: api/app.py (non-stream /chat + timeout protected)"

# -----------------------------
# 3) Run-all script (GUI FIRST)
# -----------------------------
$runAll = Join-Path $RepoRoot "scripts\Run-CITLAdvisor.ps1"
Backup-File $runAll

$runAllText = @'
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot

# 1) Start UI FIRST (so it is demo-ready immediately)
Start-Process powershell -ArgumentList @(
  "-NoExit",
  "-Command",
  "cd `"$RepoRoot\advisor-ui`"; npm install; npm run dev -- --port 5173 --strictPort"
)

Start-Sleep -Seconds 2
Start-Process "http://localhost:5173/"

# 2) Start API
Start-Process powershell -ArgumentList @(
  "-NoExit",
  "-Command",
  "cd `"$RepoRoot`"; `"$RepoRoot\venv\Scripts\python.exe`" -m uvicorn api.app:app --reload --port 8000"
)

# 3) Start Ollama (if not already)
Start-Process powershell -ArgumentList @(
  "-NoExit",
  "-Command",
  "ollama serve"
)
'@

Set-Content -Path $runAll -Encoding UTF8 -Value $runAllText
Write-Host "Wrote launcher: scripts\Run-CITLAdvisor.ps1"

Write-Host "DONE. Next: run .\scripts\Run-CITLAdvisor.ps1"
