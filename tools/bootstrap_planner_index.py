from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from api.planner_core import normalize_program_from_pdf, extract_text_from_pdf

PLANNER_DIR = ROOT / "snapshots" / "planner"
PROGRAMS_FILE = PLANNER_DIR / "programs_index.json"


def load_existing() -> list[dict[str, Any]]:
    if not PROGRAMS_FILE.exists():
        return []
    try:
        payload = json.loads(PROGRAMS_FILE.read_text(encoding="utf-8"))
        programs = payload.get("programs") if isinstance(payload, dict) else []
        if isinstance(programs, list):
            return [x for x in programs if isinstance(x, dict)]
    except Exception:
        pass
    return []


def main() -> None:
    ap = argparse.ArgumentParser(description="Bootstrap planner program index from local PDFs.")
    ap.add_argument(
        "--globs",
        nargs="+",
        default=["private/*.pdf", "snapshots/programs/**/*.pdf"],
        help="One or more PDF globs relative to project root.",
    )
    ap.add_argument("--replace", action="store_true", help="Replace existing programs file instead of appending.")
    args = ap.parse_args()

    PLANNER_DIR.mkdir(parents=True, exist_ok=True)

    found_pdfs: list[Path] = []
    for g in args.globs:
        found_pdfs.extend(sorted(ROOT.glob(g)))
    found_pdfs = [p for p in found_pdfs if p.is_file()]

    if not found_pdfs:
        raise SystemExit("No PDFs found for the provided globs.")

    by_id: dict[str, dict[str, Any]] = {}
    if not args.replace:
        for p in load_existing():
            by_id[str(p.get("program_id") or "")] = p

    imported = 0
    for pdf in found_pdfs:
        try:
            text = extract_text_from_pdf(pdf)
        except Exception:
            continue
        if not text.strip():
            continue
        doc = normalize_program_from_pdf(text, source_pdf=str(pdf), fallback_name=pdf.stem)
        # Skip likely-garbled OCR/text extraction outputs.
        alpha_words = re.findall(r"[A-Za-z]{3,}", str(doc.get("program_name") or ""))
        if len(alpha_words) < 2:
            continue
        by_id[str(doc["program_id"])] = doc
        imported += 1

    programs_out = list(by_id.values())
    PROGRAMS_FILE.write_text(
        json.dumps(
            {
                "generated_at": datetime.utcnow().isoformat() + "Z",
                "count": len(programs_out),
                "programs": programs_out,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    print(f"Wrote {PROGRAMS_FILE} | imported={imported} | total={len(programs_out)}")


if __name__ == "__main__":
    main()
