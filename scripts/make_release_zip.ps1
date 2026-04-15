param(
  [switch]$ForceCanonical
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Run from repo root OR anywhere
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Split-Path -Parent $Here

function Write-Utf8([string]$Path, [string]$Content) {
  $dir = Split-Path -Parent $Path
  if ($dir -and !(Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  Set-Content -Path $Path -Value $Content -Encoding UTF8
}

function Backup-File([string]$Path) {
  if (Test-Path $Path) {
    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    Copy-Item $Path "$Path.bak_$ts" -Force
  }
}

# ----------------------------
# Optional: hard reset known-good canonical files to avoid drift
# ----------------------------
if ($ForceCanonical) {
  $ApiApp = Join-Path $Root "api\app.py"
  $ToolDb = Join-Path $Root "tools\build_schedule_offerings_sqlite.py"

  Backup-File $ApiApp
  Backup-File $ToolDb

  $ApiCanonical = @'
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
@app.get("/")
def root():
    return {"service": "academic-advisor-api", "health": "/health", "docs": "/docs"}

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

  $ToolCanonical = @'
from __future__ import annotations

import json
import re
import sqlite3
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
IN_JSON = ROOT / "data" / "baseline" / "schedules_2020_2021.json"
OUT_DB = ROOT / "data" / "baseline" / "schedule_offerings.sqlite"

TERM_FROM_FILENAME = [
    (re.compile(r"Fall", re.I), "FALL"),
    (re.compile(r"Winter", re.I), "WINTER"),
    (re.compile(r"Spring", re.I), "SPRING"),
    (re.compile(r"Summer", re.I), "SUMMER"),
]
YEAR_RE = re.compile(r"(19|20)\d{2}")

STATUS_RE = re.compile(r"\b(Open|Full|Waitlist|Cancelled|Closed)\b", re.I)
DELIVERY_RE = re.compile(r"\b(ONLINE|HYBRID|IN\s*PERSON|IN-PERSON|WEB|ZOOM)\b", re.I)
INSTR_RE = re.compile(r"\b([A-Z]{5,12}[A-Z0-9]{0,4})\b")

def guess_term(pdf_name: str) -> str:
    season = None
    for rx, lab in TERM_FROM_FILENAME:
        if rx.search(pdf_name):
            season = lab
            break
    year_m = YEAR_RE.search(pdf_name)
    year = year_m.group(0) if year_m else "UNK"
    return f"{season or 'UNK'} {year}"

def best_effort_status(text: str) -> str | None:
    m = STATUS_RE.search(text)
    return m.group(1).capitalize() if m else None

def best_effort_delivery(text: str) -> str | None:
    m = DELIVERY_RE.search(text)
    if not m:
        return None
    t = m.group(1).upper().replace("IN PERSON", "IN_PERSON").replace("IN-PERSON", "IN_PERSON")
    return t

def best_effort_instructor(text: str) -> str | None:
    toks = INSTR_RE.findall(text)
    if not toks:
        return None
    return toks[-1]

def main() -> None:
    if not IN_JSON.exists():
        raise SystemExit(f"Missing input JSON: {IN_JSON}")

    data: dict[str, Any] = json.loads(IN_JSON.read_text(encoding="utf-8"))

    conn = sqlite3.connect(OUT_DB)
    cur = conn.cursor()

    cur.executescript(r"""
    PRAGMA journal_mode=WAL;

    DROP TABLE IF EXISTS offerings;
    CREATE TABLE offerings (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      term TEXT,
      course_code TEXT,
      title TEXT,
      credits REAL,
      status TEXT,
      delivery TEXT,
      instructor TEXT,
      source_pdf TEXT,
      raw_context TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_offerings_course ON offerings(course_code);
    CREATE INDEX IF NOT EXISTS idx_offerings_term ON offerings(term);
    """)

    inserted = 0
    for sched in data.get("schedules", []):
        src = sched.get("source_pdf") or ""
        term = guess_term(src)

        for e in sched.get("entries", []):
            course = e.get("course")
            title = e.get("title")
            credits = e.get("credits")
            ctx = e.get("raw_context") or []
            ctx_text = "\n".join(ctx)

            status = best_effort_status(ctx_text)
            delivery = best_effort_delivery(ctx_text)
            instructor = best_effort_instructor(ctx_text)

            cur.execute(
                """INSERT INTO offerings(term, course_code, title, credits, status, delivery, instructor, source_pdf, raw_context)
                   VALUES(?,?,?,?,?,?,?,?,?)""",
                (term, course, title, credits, status, delivery, instructor, src, ctx_text),
            )
            inserted += 1

    conn.commit()
    conn.close()
    print(f"Wrote {OUT_DB} with {inserted} offerings.")

if __name__ == "__main__":
    main()
'@

  Write-Utf8 $ApiApp $ApiCanonical
  Write-Utf8 $ToolDb $ToolCanonical
  Write-Host "Applied canonical app.py and build_schedule_offerings_sqlite.py"
}

# ----------------------------
# Build release ZIP
# ----------------------------
$ts = Get-Date -Format "yyyyMMdd_HHmmss"
$ReleaseDir = Join-Path $Root "releases"
$Stage = Join-Path $ReleaseDir "stage_$ts"
$ZipOut = Join-Path $ReleaseDir "advisor_release_$ts.zip"

New-Item -ItemType Directory -Force -Path $ReleaseDir | Out-Null
New-Item -ItemType Directory -Force -Path $Stage | Out-Null

# What we ship (no venv, no node_modules)
$CopyList = @(
  "api",
  "tools",
  "advisor-ui",
  "data\baseline",
  "requirements.txt",
  "vite.config.js",
  "package-lock.json"
)

foreach ($rel in $CopyList) {
  $src = Join-Path $Root $rel
  if (!(Test-Path $src)) { Write-Host "WARN missing: $rel"; continue }

  $dst = Join-Path $Stage $rel
  $dstParent = Split-Path -Parent $dst
  if ($dstParent -and !(Test-Path $dstParent)) { New-Item -ItemType Directory -Force -Path $dstParent | Out-Null }

  if ((Get-Item $src).PSIsContainer) {
    robocopy $src $dst /E /XD node_modules venv __pycache__ .git /NFL /NDL /NJH /NJS | Out-Null
  } else {
    Copy-Item $src $dst -Force
  }
}

# Add RUNME.ps1 inside ZIP
$RunMe = @'
# RUNME.ps1 (no personal identifiers; portable)
# 1) Create + activate venv
python -m venv venv
.\venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
python -m pip install -r requirements.txt

# 2) Build offerings DB (requires schedules_2020_2021.json present)
python .\tools\build_schedule_offerings_sqlite.py

# 3) Start API
# (leave this running)
python -m uvicorn api.app:app --reload --port 8000

# 4) In a second terminal: start UI
# cd advisor-ui
# npm install
# npm run dev
'@
Write-Utf8 (Join-Path $Stage "RUNME.ps1") $RunMe

# Add README
$Readme = @"
Academic Advisor Release Package

Start here:
  1) Run: .\RUNME.ps1

Useful URLs:
  API root: http://127.0.0.1:8000/
  API docs: http://127.0.0.1:8000/docs
  Health:   http://127.0.0.1:8000/health

Notes:
  - node_modules and venv are intentionally not shipped.
  - schedules_2020_2021.json must exist under data\baseline\.
  - Ollama must be running for /chat:
      ollama serve
"@
Write-Utf8 (Join-Path $Stage "README_RUN.txt") $Readme

# Hash manifest
$manifestPath = Join-Path $Stage "manifest.sha256"
$hashLines = @()
Get-ChildItem -Path $Stage -Recurse -File | ForEach-Object {
  $h = Get-FileHash $_.FullName -Algorithm SHA256
  $rel = $_.FullName.Substring($Stage.Length).TrimStart('\')
  $hashLines += "$($h.Hash)  $rel"
}
Write-Utf8 $manifestPath ($hashLines -join "`n")

# Zip
if (Test-Path $ZipOut) { Remove-Item $ZipOut -Force }
Compress-Archive -Path (Join-Path $Stage "*") -DestinationPath $ZipOut -Force

Write-Host "DONE"
Write-Host "Release ZIP: $ZipOut"
Write-Host "Stage folder: $Stage"
