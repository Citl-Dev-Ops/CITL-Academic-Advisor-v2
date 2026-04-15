import argparse
import hashlib
import json
import re
from pathlib import Path

def sha1_file(path: Path) -> str:
    h = hashlib.sha1()
    with path.open("rb") as f:
        for b in iter(lambda: f.read(1024 * 1024), b""):
            h.update(b)
    return h.hexdigest()

def normalize(text: str) -> str:
    text = text.replace("\u00a0", " ")
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()

def chunk_text(text: str, chunk_chars: int, overlap: int):
    if not text:
        return []
    chunks = []
    i = 0
    n = len(text)
    while i < n:
        j = min(i + chunk_chars, n)
        chunk = text[i:j].strip()
        if chunk:
            chunks.append((i, j, chunk))
        if j >= n:
            break
        i = max(0, j - overlap)
    return chunks

def extract_pages_pypdf(pdf_path: Path):
    # Works with pypdf or PyPDF2
    try:
        from pypdf import PdfReader
    except Exception:
        from PyPDF2 import PdfReader  # type: ignore

    reader = PdfReader(str(pdf_path))
    pages = []
    for idx, page in enumerate(reader.pages, start=1):
        try:
            t = page.extract_text() or ""
        except Exception:
            t = ""
        pages.append((idx, t))
    return pages

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", default=".", help="Folder containing PDFs (default: .)")
    ap.add_argument("--out", default="data/pdf_index.jsonl", help="Output JSONL path")
    ap.add_argument("--chunk_chars", type=int, default=1400)
    ap.add_argument("--overlap", type=int, default=200)
    args = ap.parse_args()

    root = Path(args.input).resolve()
    out_path = Path(args.out).resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)

    pdfs = sorted(root.glob("*.pdf"))
    if not pdfs:
        print(f"No PDFs found in {root}")
        return

    # Try extractor early to fail clearly
    try:
        _ = extract_pages_pypdf(pdfs[0])
    except Exception as e:
        print("PDF extraction failed. Install a PDF lib in your venv:")
        print("  pip install pypdf")
        print("OR:")
        print("  pip install PyPDF2")
        raise

    total_chunks = 0
    with out_path.open("w", encoding="utf-8") as out:
        for pdf in pdfs:
            file_hash = sha1_file(pdf)
            doc_id = f"{pdf.stem}__{file_hash[:10]}"

            pages = extract_pages_pypdf(pdf)
            for page_num, raw_text in pages:
                text = normalize(raw_text)
                # Some PDFs have image-only pages; keep a marker so you know.
                if not text:
                    continue

                for k, (a, b, chunk) in enumerate(chunk_text(text, args.chunk_chars, args.overlap), start=1):
                    rec = {
                        "doc_id": doc_id,
                        "file_name": pdf.name,
                        "source_path": str(pdf),
                        "page": page_num,
                        "chunk_id": f"{doc_id}-p{page_num}-c{k}",
                        "char_start": a,
                        "char_end": b,
                        "word_count": len(chunk.split()),
                        "text": chunk,
                    }
                    out.write(json.dumps(rec, ensure_ascii=False) + "\n")
                    total_chunks += 1

            print(f"Indexed: {pdf.name} -> doc_id={doc_id}")

    print(f"\nDONE: wrote {total_chunks} chunks to {out_path}")

if __name__ == "__main__":
    main()
