Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot

function Backup-File([string]$Path) {
  if (Test-Path $Path) {
    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    Copy-Item $Path "$Path.bak_$ts" -Force
  }
}

# --- Ensure folders ---
New-Item -ItemType Directory -Force -Path (Join-Path $Root "tools") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Root "snapshots\audit\exports") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Root "data\baseline") | Out-Null

# --- Write tools\build_schedule_offerings_sqlite.py ---
$ToolPath = Join-Path $Root "tools\build_schedule_offerings_sqlite.py"
$ToolContent = @"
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
    tokens = INSTR_RE.findall(text)
    if not tokens:
        return None
    return tokens[-1]

def main() -> None:
    if not IN_JSON.exists():
        raise SystemExit(f"Missing input JSON: {IN_JSON}")

    data: dict[str, Any] = json.loads(IN_JSON.read_text(encoding="utf-8"))

    conn = sqlite3.connect(OUT_DB)
    cur = conn.cursor()

    cur.executescript(r\"\"\"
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
    \"\"\")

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
                \"\"\"INSERT INTO offerings(term, course_code, title, credits, status, delivery, instructor, source_pdf, raw_context)
                   VALUES(?,?,?,?,?,?,?,?,?)\"\"\",
                (term, course, title, credits, status, delivery, instructor, src, ctx_text),
            )
            inserted += 1

    conn.commit()
    conn.close()
    print(f"Wrote {OUT_DB} with {inserted} offerings.")

if __name__ == "__main__":
    main()
"@

Set-Content -Path $ToolPath -Value $ToolContent -Encoding UTF8
Write-Host "Wrote: $ToolPath"

# --- Patch api\app.py ---
$AppPath = Join-Path $Root "api\app.py"
if (!(Test-Path $AppPath)) {
  throw "Missing api\app.py. If your FastAPI entrypoint is different, tell me the filename under api\."
}

Backup-File $AppPath
$App = Get-Content $AppPath -Raw

# Ensure sqlite3 import
if ($App -notmatch '(?m)^\s*import\s+sqlite3\s*$') {
  # Insert after `import json` if present, else at top after __future__
  if ($App -match '(?m)^\s*import\s+json\s*$') {
    $App = $App -replace '(?m)^\s*import\s+json\s*$',"import json`nimport sqlite3"
  } else {
    $App = "import sqlite3`n" + $App
  }
}

# Ensure DB_PATH constant (after SCHEDULES_JSON if present)
if ($App -notmatch '(?m)^\s*DB_PATH\s*=') {
  if ($App -match '(?m)^\s*SCHEDULES_JSON\s*=.*$') {
    $App = $App -replace '(?m)^(?<line>\s*SCHEDULES_JSON\s*=.*)$', '${line}' + "`nDB_PATH = PROJECT_ROOT / `"data`" / `"baseline`" / `"schedule_offerings.sqlite`""
  } else {
    # Fallback: append near top
    $App = "DB_PATH = PROJECT_ROOT / `"data`" / `"baseline`" / `"schedule_offerings.sqlite`"`n" + $App
  }
}

# Insert /offerings endpoint before `class ChatIn` if missing
if ($App -notmatch '/offerings') {
  $OfferingsBlock = @"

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
"@

  if ($App -match '(?m)^\s*class\s+ChatIn\b') {
    $App = $App -replace '(?m)^\s*class\s+ChatIn\b', ($OfferingsBlock + "`n`nclass ChatIn")
  } else {
    # Append at end if marker not found
    $App = $App + "`n" + $OfferingsBlock
  }
}

Set-Content -Path $AppPath -Value $App -Encoding UTF8
Write-Host "Patched: $AppPath (backup created)"
