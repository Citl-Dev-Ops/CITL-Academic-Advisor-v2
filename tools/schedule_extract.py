import re, json, sys
from pathlib import Path
try:
    from pypdf import PdfReader
except Exception:
    try:
        from PyPDF2 import PdfReader  # type: ignore
    except Exception as e:
        raise SystemExit("Missing PDF library. In venv run: pip install pypdf") from e
# Matches:
#   ABDY101
#   ABDY 101
#   A B D Y 101
COURSE_RE = re.compile(r"\b([A-Z](?:\s*[A-Z]){1,5})\s*[- ]?\s*(\d{3})\b")
def extract(pdf_path: Path):
    reader = PdfReader(str(pdf_path))
    hits = []
    pages_total = len(reader.pages)
    pages_with_text = 0
    for i, page in enumerate(reader.pages, start=1):
        text = page.extract_text() or ""
        if text.strip():
            pages_with_text += 1
        for m in COURSE_RE.finditer(text):
            subj_raw, num = m.group(1), m.group(2)
            subj = re.sub(r"\s+", "", subj_raw)  # "A B D Y" -> "ABDY"
            hits.append({"page": i, "course": f"{subj}{num}"})
    return pages_total, pages_with_text, hits
def main():
    if len(sys.argv) < 3:
        print("usage: python schedule_extract.py <pdf> <out.json>")
        raise SystemExit(2)
    pdf = Path(sys.argv[1])
    if not pdf.exists():
        raise SystemExit(f"PDF not found: {pdf}")
    out = Path(sys.argv[2])
    pages_total, pages_with_text, hits = extract(pdf)
    data = {
        "file": pdf.name,
        "pages_total": pages_total,
        "pages_with_text": pages_with_text,
        "hits": hits,
    }
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, indent=2), encoding="utf-8")
    print(f"Wrote {out} ({len(hits)} course tokens)")
    if pages_with_text == 0:
        print("WARNING: No extractable text found. PDF may be image-only (OCR needed).", file=sys.stderr)
    elif len(hits) == 0:
        print("WARNING: Text found but no course tokens matched. PDF formatting may differ.", file=sys.stderr)
if __name__ == "__main__":
    main()
