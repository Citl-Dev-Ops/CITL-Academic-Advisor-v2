from __future__ import annotations

import json
import re
from dataclasses import dataclass, asdict
from pathlib import Path
from typing import Any, Iterable

from pypdf import PdfReader


# --------- Regex building blocks ---------

# Course code patterns you’ll see in WA CC systems:
# e.g., "ENGL&101", "MATH 141", "CMST&220", "ACCT 201"
COURSE_CODE_RE = re.compile(
    r"\b(?P<subj>[A-Z]{2,6})(?:&|\s)?(?P<num>\d{3}[A-Z]?)\b"
)

# Credits: "5", "5.0", "5 cr", "5 credits"
CREDITS_RE = re.compile(r"\b(?P<cr>\d+(?:\.\d+)?)\s*(?:cr|credits?)?\b", re.IGNORECASE)

# Quarter/term headings often present in pathway docs
TERM_HDR_RE = re.compile(r"\b(Fall|Winter|Spring|Summer)\b", re.IGNORECASE)


@dataclass
class CourseItem:
    code: str
    title: str | None
    credits: float | None
    raw: str


@dataclass
class TermBlock:
    term: str
    items: list[CourseItem]


@dataclass
class ProgramDoc:
    program_id: str
    program_name: str
    award: str | None
    total_credits: float | None
    terms: list[TermBlock]
    required: list[CourseItem]
    notes: list[str]
    source_pdf: str


def _read_pdf_text(path: Path) -> str:
    reader = PdfReader(str(path))
    parts: list[str] = []
    for page in reader.pages:
        txt = page.extract_text() or ""
        parts.append(txt)

    text = "\n".join(parts)

    # cleanup common PDF artifacts
    text = text.replace("\r", "\n")
    # join hyphenated line breaks: "comput-\ner" -> "computer"
    text = re.sub(r"(\w)-\n(\w)", r"\1\2", text)
    # collapse excessive whitespace while preserving line breaks
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)

    return text.strip()


def _guess_program_name(text: str, fallback: str) -> str:
    """
    Heuristic: many pathway PDFs start with a big title near the top.
    We take first 15 lines and pick the longest “title-ish” line.
    """
    lines = [ln.strip() for ln in text.splitlines()[:30] if ln.strip()]
    if not lines:
        return fallback

    # Filter out junky lines (page numbers, “Pathway”, etc.)
    def ok(line: str) -> bool:
        if len(line) < 6:
            return False
        if re.fullmatch(r"\d+(/\d+)?", line):
            return False
        if "page" in line.lower():
            return False
        return True

    candidates = [ln for ln in lines if ok(ln)]
    if not candidates:
        return fallback

    # Pick the longest candidate, usually the program title
    return max(candidates, key=len)


def _guess_award(text: str) -> str | None:
    # Common awards: AA, AAS, AAS-T, BAS, Cert, etc.
    m = re.search(r"\b(AAS-?T|AAS|AA|AS|BAS|Certificate|Cert)\b", text, re.IGNORECASE)
    return m.group(1) if m else None


def _guess_total_credits(text: str) -> float | None:
    # Look for “Total Credits” like lines
    m = re.search(r"(Total\s+Credits|Program\s+Credits|Credits\s+Required)\s*[:\-]?\s*(\d+(?:\.\d+)?)",
                  text, re.IGNORECASE)
    if m:
        try:
            return float(m.group(2))
        except ValueError:
            return None
    return None


def _normalize_course_code(code: str) -> str:
    # Make "MATH141" => "MATH 141", "ENGL&101" => "ENGL&101"
    m = COURSE_CODE_RE.search(code)
    if not m:
        return code.strip()
    subj = m.group("subj").upper()
    num = m.group("num").upper()
    # keep & if present in original token
    amp = "&" if "&" in code else " "
    return f"{subj}{amp}{num}"


def _parse_course_line(line: str) -> CourseItem | None:
    # Need a course code to qualify
    m = COURSE_CODE_RE.search(line)
    if not m:
        return None

    code_token = m.group(0)
    code = _normalize_course_code(code_token)

    # Guess credits from the end of line if present
    credits = None
    # try: last numeric token is usually credits (not always, but good first pass)
    nums = [float(x) for x in re.findall(r"\b\d+(?:\.\d+)?\b", line)]
    if nums:
        # Heuristic: credits tend to be 1-15; pick the last in that range
        for n in reversed(nums):
            if 0.5 <= n <= 20:
                credits = float(n)
                break

    # Remove code and credits to estimate title
    title = line
    title = title.replace(code_token, "").strip(" -:\t")
    if credits is not None:
        title = re.sub(rf"\b{credits:g}\b\s*(?:cr|credits?)?\b", "", title, flags=re.IGNORECASE).strip(" -:\t")
    title = title if title and len(title) >= 3 else None

    return CourseItem(code=code, title=title, credits=credits, raw=line.strip())


def _split_into_term_blocks(text: str) -> list[TermBlock]:
    """
    If the PDF has explicit quarter headings, group course lines under them.
    Otherwise return [] and we’ll fall back to “required” extraction.
    """
    lines = [ln.strip() for ln in text.splitlines()]
    blocks: list[TermBlock] = []
    current_term: str | None = None
    current_items: list[CourseItem] = []

    for ln in lines:
        if not ln:
            continue
        tm = TERM_HDR_RE.search(ln)
        if tm and len(ln) <= 30:
            # flush previous
            if current_term and current_items:
                blocks.append(TermBlock(term=current_term.title(), items=current_items))
            current_term = tm.group(1).title()
            current_items = []
            continue

        item = _parse_course_line(ln)
        if item and current_term:
            current_items.append(item)

    if current_term and current_items:
        blocks.append(TermBlock(term=current_term.title(), items=current_items))

    return blocks


def _extract_required_courses(text: str) -> list[CourseItem]:
    """
    Grab any line that looks like a course entry. De-dup by code+raw.
    """
    items: list[CourseItem] = []
    seen: set[tuple[str, str]] = set()

    for ln in text.splitlines():
        ln = ln.strip()
        if not ln:
            continue
        item = _parse_course_line(ln)
        if not item:
            continue
        key = (item.code, item.raw)
        if key in seen:
            continue
        seen.add(key)
        items.append(item)

    return items


def _program_id_from_name(name: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9]+", "-", name.strip().lower()).strip("-")
    return slug[:80] if slug else "unknown-program"


def extract_pdf(path: Path) -> ProgramDoc:
    text = _read_pdf_text(path)
    program_name = _guess_program_name(text, fallback=path.stem)
    award = _guess_award(text)
    total_credits = _guess_total_credits(text)

    terms = _split_into_term_blocks(text)
    required = _extract_required_courses(text)

    notes: list[str] = []
    # keep a few policy-ish lines for later manual review
    for ln in text.splitlines():
        l = ln.strip()
        if re.search(r"\b(minimum grade|prereq|prerequisite|residency|application|selective)\b", l, re.IGNORECASE):
            if 20 <= len(l) <= 220:
                notes.append(l)
        if len(notes) >= 25:
            break

    return ProgramDoc(
        program_id=_program_id_from_name(program_name),
        program_name=program_name,
        award=award,
        total_credits=total_credits,
        terms=terms,
        required=required,
        notes=notes,
        source_pdf=str(path),
    )


def main() -> None:
    pdf_dir = Path("snapshots/programs/pdf_2022")
    out_path = Path("snapshots/programs/programs_2022.json")

    if not pdf_dir.exists():
        raise SystemExit(f"Missing folder: {pdf_dir} (put your 2022 pathway PDFs there)")

    pdfs = sorted(pdf_dir.glob("*.pdf"))
    if not pdfs:
        raise SystemExit(f"No PDFs found in: {pdf_dir}")

    programs: list[dict[str, Any]] = []
    for p in pdfs:
        doc = extract_pdf(p)
        programs.append(asdict(doc))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps({"snapshot_year": 2022, "programs": programs}, indent=2), encoding="utf-8")
    print(f"Wrote: {out_path} ({len(programs)} programs)")

    # Quick summary
    for pr in programs[:10]:
        nm = pr["program_name"]
        tc = pr["total_credits"]
        aw = pr["award"]
        print(f"- {nm} | award={aw} | total_credits={tc} | required_lines={len(pr['required'])}")


if __name__ == "__main__":
    main()
