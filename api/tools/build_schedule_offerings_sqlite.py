import json

def _safe_json_loads(s, label="json input"):
    """
    Fail-usefully wrapper around _safe_json_loads() that catches the common
    "Expecting value: line 1 column 1" case (empty/blank input).
    """
    if s is None:
        raise ValueError(f"{label} is None; cannot parse JSON.")
    if not str(s).strip():
        raise ValueError(f"{label} is empty/blank; cannot parse JSON.")
    try:
        return _safe_json_loads(s)
    except json.JSONDecodeError as e:
        head = str(s)[:300]
        raise ValueError(f"{label} is not valid JSON. First 300 chars: {head!r}") from e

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

# Heuristics (v1): extract a few fields but keep raw_context as truth
STATUS_RE = re.compile(r"\b(Open|Full|Waitlist|Cancelled|Closed)\b", re.I)
DELIVERY_RE = re.compile(r"\b(ONLINE|HYBRID|IN\s*PERSON|IN-PERSON|WEB|ZOOM)\b", re.I)
INSTR_RE = re.compile(r"\b([A-Z]{5,12}[A-Z0-9]{0,4})\b")  # e.g. NEWCOMEJ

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
    # last ALLCAPS token often instructor code (your sample: NEWCOMEJ)
    tokens = INSTR_RE.findall(text)
    if not tokens:
        return None
    return tokens[-1]

def main() -> None:
    data: dict[str, Any] = _safe_json_loads(IN_JSON.read_text(encoding="utf-8"))

    conn = sqlite3.connect(OUT_DB)
    cur = conn.cursor()

    cur.executescript("""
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

    CREATE INDEX idx_offerings_course ON offerings(course_code);
    CREATE INDEX idx_offerings_term ON offerings(term);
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
    print(f"Wrote {OUT_DB} with {inserted} offerings (raw entries).")

if __name__ == "__main__":
    main()
