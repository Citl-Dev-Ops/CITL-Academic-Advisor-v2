Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot
$ApiApp = Join-Path $Root "api\app.py"
if (!(Test-Path $ApiApp)) { throw "Missing: $ApiApp" }

function Backup-File([string]$Path) {
  $ts = Get-Date -Format "yyyyMMdd_HHmmss"
  Copy-Item $Path "$Path.bak_$ts" -Force
  Write-Host "Backup: $Path.bak_$ts"
}

Backup-File $ApiApp

$Content = @'
from __future__ import annotations

import json
import os
import sqlite3
from pathlib import Path
from typing import Any, Dict, List, Optional

import requests
from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

# ----------------------------
# Paths / Baseline
# ----------------------------
PROJECT_ROOT = Path(__file__).resolve().parents[1]
BASELINE_DIR = PROJECT_ROOT / "data" / "baseline"
SCHEDULES_JSON = BASELINE_DIR / "schedules_2020_2021.json"
DB_PATH = BASELINE_DIR / "schedule_offerings.sqlite"

# ----------------------------
# Ollama
# ----------------------------
OLLAMA_HOST = os.getenv("OLLAMA_HOST", "http://127.0.0.1:11434")
OLLAMA_MODEL_DEFAULT = os.getenv("OLLAMA_MODEL", "llama3.1:8b")

# ----------------------------
# App MUST be defined before decorators
# ----------------------------
app = FastAPI()

# --- CORS (dev): allow Vite on any localhost port (5173/5174/etc) ---
app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r"^http://(localhost|127\.0\.0\.1):\d+$",
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# ----------------------------
# In-memory cache for schedules
# ----------------------------
_SCHEDULE_CACHE: Optional[Dict[str, Any]] = None

def _load_schedules() -> Dict[str, Any]:
    global _SCHEDULE_CACHE
    if _SCHEDULE_CACHE is not None:
        return _SCHEDULE_CACHE
    if not SCHEDULES_JSON.exists():
        raise HTTPException(404, f"Missing baseline file: {SCHEDULES_JSON}")
    _SCHEDULE_CACHE = json.loads(SCHEDULES_JSON.read_text(encoding="utf-8"))
    return _SCHEDULE_CACHE

def _flatten_courses(data: Dict[str, Any]) -> List[Dict[str, Any]]:
    out: List[Dict[str, Any]] = []
    for sched in data.get("schedules", []):
        src = sched.get("source_pdf")
        for e in sched.get("entries", []):
            out.append(
                {
                    "course": e.get("course"),
                    "title": e.get("title"),
                    "credits": e.get("credits"),
                    "status": e.get("status"),
                    "delivery": e.get("delivery"),
                    "instructor": e.get("instructor"),
                    "source_pdf": e.get("source_pdf") or src,
                    "raw_context": e.get("raw_context"),
                }
            )
    return out

def _norm(s: str) -> str:
    return (s or "").strip().lower()

# ----------------------------
# Models
# ----------------------------
class ChatIn(BaseModel):
    message: str
    model: Optional[str] = None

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

    data = _load_schedules()
    rows = _flatten_courses(data)

    needle = _norm(qn)
    hits: List[Dict[str, Any]] = []
    for r in rows:
        blob = " ".join(
            [
                str(r.get("course") or ""),
                str(r.get("title") or ""),
                str(r.get("source_pdf") or ""),
                json.dumps(r.get("raw_context") or [], ensure_ascii=False),
            ]
        ).lower()
        if needle in blob:
            hits.append(r)
            if len(hits) >= limit:
                break

    return {"query": q, "count": len(hits), "results": hits}

@app.get("/offerings")
def offerings(q: str = "", limit: int = 50):
    if not DB_PATH.exists():
        raise HTTPException(404, "schedule_offerings.sqlite not found; run tools/build_schedule_offerings_sqlite.py")

    qn = q.strip()
    if not qn:
        return {"query": q, "count": 0, "results": []}

    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    cur = conn.cursor()

    like = f"%{qn}%"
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
    return {"query": q, "count": len(rows), "results": rows}

@app.post("/chat")
def chat(body: ChatIn):
    prompt = (body.message or "").strip()
    if not prompt:
        return {"reply": ""}

    model = body.model or OLLAMA_MODEL_DEFAULT

    try:
        r = requests.post(
            f"{OLLAMA_HOST}/api/generate",
            json={"model": model, "prompt": prompt, "stream": False},
            timeout=120,
        )
        r.raise_for_status()
        data = r.json()
        return {"reply": data.get("response", "")}
    except requests.RequestException as e:
        raise HTTPException(502, f"Ollama call failed: {e}")
'@

Set-Content -Path $ApiApp -Value $Content -Encoding UTF8
Write-Host "Rebuilt: $ApiApp"
