import json, sys
from pathlib import Path
from collections import Counter
def load_hits(p: Path):
    obj = json.loads(p.read_text(encoding="utf-8"))
    return obj.get("file"), [h["course"] for h in obj.get("hits", [])]
if __name__ == "__main__":
    if len(sys.argv) < 4:
        print("usage: python schedule_delta.py <baseline.json> <current.json> <out_delta.json>")
        raise SystemExit(2)
    base_p = Path(sys.argv[1])
    cur_p  = Path(sys.argv[2])
    out_p  = Path(sys.argv[3])
    if not base_p.exists():
        raise SystemExit(f"Missing baseline json: {base_p}")
    if not cur_p.exists():
        raise SystemExit(f"Missing current json: {cur_p}")
    base_file, base_courses = load_hits(base_p)
    cur_file,  cur_courses  = load_hits(cur_p)
    b = Counter(base_courses)
    c = Counter(cur_courses)
    added = sorted([k for k in c.keys() if k not in b])
    removed = sorted([k for k in b.keys() if k not in c])
    freq_changed = sorted([k for k in c.keys() & b.keys() if c[k] != b[k]])
    delta = {
        "baseline": base_file,
        "current": cur_file,
        "added_courses": added,
        "removed_courses": removed,
        "frequency_changed_courses": [{"course": k, "baseline_count": b[k], "current_count": c[k]} for k in freq_changed],
        "notes": [
            "Token-based delta: counts course-code occurrences as a proxy for number of sections.",
            "If a PDF is image-only, extraction will miss content (OCR needed)."
        ],
    }
    out_p.parent.mkdir(parents=True, exist_ok=True)
    out_p.write_text(json.dumps(delta, indent=2), encoding="utf-8")
    print(f"Wrote {out_p}")
