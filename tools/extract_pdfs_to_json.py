from __future__ import annotations

import argparse
import json
import re
from dataclasses import dataclass, asdict
from pathlib import Path
from typing import Any, Iterable

from pypdf import PdfReader


COURSE_CODE_RE = re.compile(r"\b([A-Z]{2,6})(?:&|\s)?(\d{3}[A-Z]?)\b")
CREDITS_RE = re.compile(r"\b(\d+(?:\.\d+)?)\s*(?:cr|credits?)\b", re.IGNORECASE)

# schedule-like patterns (CRN often 5 digits; section letters/numbers vary)
CRN_RE = re.compile(r"\b(\d{5})\b")
SECTION_RE = re.compile(r"\b([A-Z]{0,2}\d{1,3}[A-Z]?)\b")

TERM_HDR_RE = re.compile(
    r"\b(Fall|Winter|Spring|Summer)\b|\b(Quarter\s*\d+)\b|\b(Term)\b",
    re.IGNORECASE,
)

def read_pdf_text(path: Path) -> str:
    reader = PdfReader(str(path))
    pages = []
    for p in reader.pages:
        pages.append(p.extract_text() or "")
    text = "\n".join(pages)
    text = text.replace("\r", "\n")
    text = re.sub(r"(\w)-\n(\w)", r"\1\2", text)          # de-hyphenate
    text = re.sub(r"[ \t]+", " ", text)                   # collapse spaces
    text = re.sub(r"\n{3,}", "\n\n", text)                # collapse blank lines
    return text.strip()


def norm_code(token: str) -> str:
    m = COURSE_CODE_RE.search(token)
    if not m:
        return token.strip()
    subj, num = m.group(1).upper(), m.group(2).upper()
    amp = "&" if "&" in token else " "
    return f"{subj}{amp}{num}"


@dataclass
class CourseItem:
    code: str
    title: str | None = None
    credits: float | None = None
    raw: str | None = None


@dataclass
class TermBlock:
    term: str
    items: list[CourseItem]


@dataclass
class PathwayProgram:
    program_id: str
    program_name: str
    award: str | None
    total_credits: float | None
    terms: list[TermBlock]
    required: list[CourseItem]
    notes: list[str]
    source_pdf: str


@dataclass
class ScheduleEntry:
    course: str
    crn: str | None
    section: str | None
    title: str | None
    credits: float | None
    raw_context: list[str]
    source_pdf: str


def guess_program_name(text: str, fallback: str) -> str:
    lines = [ln.strip() for ln in text.splitlines()[:40] if ln.strip()]
    if not lines:
        return fallback
    # choose “title-ish” lines
    candidates = []
    for ln in lines:
        if len(ln) < 6:
            continue
        if "page" in ln.lower():
            continue
        if re.fullmatch(r"\d+", ln):
            continue
        candidates.append(ln)
    return max(candidates, key=len) if candidates else fallback


def program_id(name: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9]+", "-", name.lower()).strip("-")
    return slug[:80] if slug else "unknown-program"


def guess_award(text: str) -> str | None:
    m = re.search(r"\b(AAS-?T|AAS|AA|AS|BAS|Certificate|Cert)\b", text, re.IGNORECASE)
    return m.group(1) if m else None


def guess_total_credits(text: str) -> float | None:
    m = re.search(
        r"(Total\s+Credits|Program\s+Credits|Credits\s+Required)\s*[:\-]?\s*(\d+(?:\.\d+)?)",
        text,
        re.IGNORECASE,
    )
    if not m:
        return None
    try:
        return float(m.group(2))
    except ValueError:
        return None


def parse_course_line(line: str) -> CourseItem | None:
    m = COURSE_CODE_RE.search(line)
    if not m:
        return None

    code_token = m.group(0)
    code = norm_code(code_token)

    credits = None
    cm = CREDITS_RE.search(line)
    if cm:
        try:
            credits = float(cm.group(1))
        except ValueError:
            credits = None
    else:
        nums = [float(x) for x in re.findall(r"\b\d+(?:\.\d+)?\b", line)]
        for n in reversed(nums):
            if 0.5 <= n <= 20:
                credits = float(n)
                break

    title = line.replace(code_token, "").strip(" -:\t")
    if credits is not None:
        title = re.sub(rf"\b{credits:g}\b\s*(?:cr|credits?)?\b", "", title, flags=re.IGNORECASE).strip(" -:\t")
    if title and len(title) < 3:
        title = None

    return CourseItem(code=code, title=title or None, credits=credits, raw=line.strip())


def split_terms(text: str) -> list[TermBlock]:
    lines = [ln.strip() for ln in text.splitlines()]
    blocks: list[TermBlock] = []
    current_term: str | None = None
    current_items: list[CourseItem] = []

    for ln in lines:
        if not ln:
            continue
        if TERM_HDR_RE.search(ln) and len(ln) <= 40:
            if current_term and current_items:
                blocks.append(TermBlock(term=current_term, items=current_items))
            current_term = ln.strip()
            current_items = []
            continue

        item = parse_course_line(ln)
        if item and current_term:
            current_items.append(item)

    if current_term and current_items:
        blocks.append(TermBlock(term=current_term, items=current_items))
    return blocks


def extract_pathway(pdf: Path) -> dict[str, Any]:
    text = read_pdf_text(pdf)
    name = guess_program_name(text, fallback=pdf.stem)
    doc = PathwayProgram(
        program_id=program_id(name),
        program_name=name,
        award=guess_award(text),
        total_credits=guess_total_credits(text),
        terms=split_terms(text),
        required=[ci for ci in (parse_course_line(ln.strip()) for ln in text.splitlines()) if ci],
        notes=[ln.strip() for ln in text.splitlines()
               if re.search(r"\b(prereq|minimum grade|application|selective|capstone|residency)\b", ln, re.IGNORECASE)
               and 20 <= len(ln.strip()) <= 220][:40],
        source_pdf=str(pdf),
    )
    return asdict(doc)


def extract_schedule(pdf: Path) -> dict[str, Any]:
    text = read_pdf_text(pdf)
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]

    entries: list[ScheduleEntry] = []
    # very pragmatic: find course codes, grab a window of lines around them
    for i, ln in enumerate(lines):
        m = COURSE_CODE_RE.search(ln)
        if not m:
            continue

        course = norm_code(m.group(0))
        # context window helps later tuning and is useful for GUI debug
        ctx = lines[max(0, i-2): min(len(lines), i+6)]

        crn = None
        for c in ctx:
            cm = CRN_RE.search(c)
            if cm:
                crn = cm.group(1)
                break

        credits = None
        cm2 = CREDITS_RE.search(" ".join(ctx))
        if cm2:
            try:
                credits = float(cm2.group(1))
            except ValueError:
                credits = None

        # title guess: line after course code often contains it
        title = None
        if i + 1 < len(lines):
            nxt = lines[i+1]
            if not COURSE_CODE_RE.search(nxt) and len(nxt) >= 5:
                title = nxt[:120]

        # section guess: weak heuristic; many schedules include section token near course/CRN
        section = None
        for c in ctx:
            if crn and crn in c:
                toks = c.split()
                for t in toks:
                    if SECTION_RE.fullmatch(t) and t != crn:
                        section = t
                        break

        entries.append(ScheduleEntry(
            course=course,
            crn=crn,
            section=section,
            title=title,
            credits=credits,
            raw_context=ctx,
            source_pdf=str(pdf),
        ))

    return {
        "source_pdf": str(pdf),
        "entries": [asdict(e) for e in entries],
        "entry_count": len(entries),
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["pathway", "schedule"], required=True)
    ap.add_argument("--in_glob", required=True, help=r'e.g. ".\*.pdf" or ".\docs\pathways\*.pdf"')
    ap.add_argument("--out", required=True, help=r'output json path')
    args = ap.parse_args()

    pdfs = [Path(p) for p in sorted(Path().glob(args.in_glob))]
    if not pdfs:
        raise SystemExit(f"No PDFs matched: {args.in_glob}")

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)

    if args.mode == "pathway":
        programs = [extract_pathway(p) for p in pdfs]
        out.write_text(json.dumps({"type": "pathways", "programs": programs}, indent=2), encoding="utf-8")
        print(f"Wrote {out} ({len(programs)} program docs)")
    else:
        schedules = [extract_schedule(p) for p in pdfs]
        out.write_text(json.dumps({"type": "schedules", "schedules": schedules}, indent=2), encoding="utf-8")
        total = sum(s["entry_count"] for s in schedules)
        print(f"Wrote {out} ({len(schedules)} pdfs, {total} extracted entries)")


if __name__ == "__main__":
    main()
