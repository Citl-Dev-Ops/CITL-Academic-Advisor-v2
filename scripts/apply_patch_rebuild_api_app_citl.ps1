param()

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Target   = Join-Path $RepoRoot "api\app.py"

if (!(Test-Path $Target)) {
  throw "Missing: $Target"
}

$stamp = Get-Date -Format "yyyyMMdd_HHmmss"
Copy-Item $Target "$Target.bak_$stamp" -Force

$py = @'
from __future__ import annotations

import os
import json
import sqlite3
from pathlib import Path
from typing import Any, Optional, List, Dict

import requests
from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

# ----------------------------
# Paths (DEFINE FIRST)
# ----------------------------
PROJECT_ROOT = Path(__file__).resolve().parents[1]
BASELINE_DIR = PROJECT_ROOT / "data" / "baseline"
SCHEDULES_JSON = BASELINE_DIR / "schedules_2020_2021.json"
DB_PATH = BASELINE_DIR / "schedule_offerings.sqlite"
UI_DIST = PROJECT_ROOT / "advisor-ui" / "dist"

# ----------------------------
# App (DEFINE BEFORE DECORATORS)
# ----------------------------
app = FastAPI(title="CITL Academic Advisor API")

# Vite dev servers may be 5173 or 5174 depending on port availability.
app.add_middleware(
    CORSMiddleware,
    allow_origins=[
        "http://localhost:5173",
        "http://127.0.0.1:5173",
        "http://localhost:5174",
        "http://127.0.0.1:5174",
    ],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# If you build UI for prod (npm run build), serve it from / (optional)
if UI_DIST.exists():
    app.mount("/", StaticFiles(directory=str(UI_DIST), html=True), name="ui")

# ----------------------------
# Models
# ----------------------------
class ChatRequest(BaseModel):
    model: str = os.getenv("OLLAMA_MODEL", "llama3.1:8b")
    message: str
    context: Optional[dict] = None  # optional grounding from UI

class ChatResponse(BaseModel):
    reply: str

# ----------------------------
# Helpers
# ----------------------------
_cached_schedules: Optional[dict] = None

def _load_schedules() -> dict:
    global _cached_schedules
    if _cached_schedules is None:
        if not SCHEDULES_JSON.exists():
            raise HTTPException(404, f"Missing baseline file: {SCHEDULES_JSON}")
        _cached_schedules = json.loads(SCHEDULES_JSON.read_text(encoding="utf-8"))
    return _cached_schedules

def _query_offerings_sqlite(q: str, limit: int) -> List[Dict[str, Any]]:
    if not DB_PATH.exists():
        return []
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    cur = conn.cursor()
    like = f"%{q}%"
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

# ----------------------------
# Routes
# ----------------------------
@app.get("/health")
def health():
    return {"ok": True}

@app.get("/courses")
def courses(q: str = "", limit: int = 50):
    qn = q.strip()
    if not qn:
        return {"query": q, "count": 0, "results": []}

    # Prefer SQLite if present
    rows = _query_offerings_sqlite(qn, limit)
    if rows:
        return {"query": q, "count": len(rows), "results": rows}

    # Fallback: scan baseline JSON
    data = _load_schedules()
    needle = qn.lower()
    results: List[Dict[str, Any]] = []

    for sched in data.get("schedules", []):
        for e in sched.get("entries", []):
            course = (e.get("course") or "")
            title = (e.get("title") or "")
            raw = " ".join(e.get("raw_context") or [])
            hay = f"{course} {title} {raw}".lower()
            if needle in hay:
                results.append({
                    "term": sched.get("term") or sched.get("source_pdf"),
                    "course_code": course,
                    "title": title,
                    "credits": e.get("credits"),
                    "status": None,
                    "delivery": None,
                    "instructor": None,
                    "source_pdf": e.get("source_pdf") or sched.get("source_pdf"),
                })
                if len(results) >= limit:
                    return {"query": q, "count": len(results), "results": results}

    return {"query": q, "count": len(results), "results": results}

@app.get("/offerings")
def offerings(q: str = "", limit: int = 50):
    qn = q.strip()
    if not qn:
        return {"query": q, "count": 0, "results": []}
    rows = _query_offerings_sqlite(qn, limit)
    return {"query": q, "count": len(rows), "results": rows}

@app.post("/chat", response_model=ChatResponse)
def chat(req: ChatRequest):
    ollama_host = os.getenv("OLLAMA_HOST", "http://127.0.0.1:11434").rstrip("/")

    # Build prompt (optionally grounded by structured context)
    if req.context:
        prompt = (
            "You are the CITL Academic Advisor. Use the provided CONTEXT first. "
            "If the answer is not supported by context, say what is missing.\n\n"
            f"CONTEXT (JSON):\n{json.dumps(req.context, indent=2)}\n\n"
            f"USER:\n{req.message}\n"
        )
    else:
        prompt = req.message

    try:
        r = requests.post(
            f"{ollama_host}/api/generate",
            json={"model": req.model, "prompt": prompt, "stream": False},
            timeout=120,
        )
        r.raise_for_status()
        data = r.json()
        return ChatResponse(reply=data.get("response", "") or "")
    except requests.RequestException as e:
        raise HTTPException(502, f"Ollama call failed: {e}")
'@

Set-Content -Path $Target -Encoding UTF8 -Value $py

Write-Host "Patched: $Target"
Write-Host "Backup:  $Target.bak_$stamp"
