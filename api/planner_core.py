from __future__ import annotations

import hashlib
import json
import math
import re
from collections import Counter, defaultdict
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

COURSE_TOKEN_RE = re.compile(
    r"\b(?P<subject>[A-Z]{2,6})(?P<joiner>\s*&\s*|\s+|&)?(?P<number>\d{3}[A-Z]?)\b"
)
CREDITS_RE = re.compile(r"\b(?P<credits>\d+(?:\.\d+)?)\s*(?:cr|credits?|units?)\b", re.IGNORECASE)
ITEM_NUMBER_RE = re.compile(
    r"\b(?:item|class|course)\s*(?:number|nbr|num|no\.?|#)?\s*[:#-]?\s*(?P<num>\d{4,6})\b",
    re.IGNORECASE,
)
CRN_RE = re.compile(r"\b(?P<num>\d{5})\b")
TERM_HEADER_RE = re.compile(r"\b(Fall|Winter|Spring|Summer)\b", re.IGNORECASE)
SEASON_ORDER = ["WINTER", "SPRING", "SUMMER", "FALL"]
REGEX_PATTERNS: Dict[str, re.Pattern[str]] = {
    "course_code": COURSE_TOKEN_RE,
    "item_number": ITEM_NUMBER_RE,
    "prerequisite": re.compile(r"\b(prereq(?:uisite)?s?|co-?req(?:uisite)?s?)\b", re.IGNORECASE),
    "minimum_grade": re.compile(r"\b(min(?:imum)?\s*grade|grade\s+of\s+[ABCDF][+-]?)\b", re.IGNORECASE),
    "credits": re.compile(r"\b\d+(?:\.\d+)?\s*(?:cr|credits?|units?)\b", re.IGNORECASE),
    "transfer_mandate": re.compile(r"\b(sbctc|transfer|dta|articulation|equivalenc(?:y|ies))\b", re.IGNORECASE),
    "program_totals": re.compile(r"\b(total\s+credits|credits\s+required|program\s+credits)\b", re.IGNORECASE),
    "admin_approval": re.compile(
        r"\b(advisor|department|dean|instructor|administrator|program chair)\b.{0,35}\b(approval|required)\b",
        re.IGNORECASE,
    ),
    "hard_limit": re.compile(
        r"\b(hard\s+limit|cannot\s+transfer|not\s+transferable|max(?:imum)?\s+\d+(?:\.\d+)?\s*credits?)\b",
        re.IGNORECASE,
    ),
    "incompatibility": re.compile(
        r"\b(incompatible|not\s+equivalent|does\s+not\s+apply|excluded\s+from\s+transfer)\b",
        re.IGNORECASE,
    ),
}


def extract_text_from_pdf(pdf_path: Path) -> str:
    try:
        from pypdf import PdfReader
    except Exception as e:
        raise RuntimeError(f"Missing dependency pypdf. Install with pip install pypdf. ({e})")
    reader = PdfReader(str(pdf_path))
    texts: List[str] = []
    for page in reader.pages:
        t = page.extract_text() or ""
        if t.strip():
            texts.append(t)
    text = "\n".join(texts)
    text = text.replace("\r", "\n")
    text = re.sub(r"(\w)-\n(\w)", r"\1\2", text)
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()


def _looks_like_garbled_pdf_text(text: str) -> bool:
    sample = (text or "")[:20000]
    if not sample.strip():
        return True
    total_chars = len(sample)
    alpha = sum(1 for ch in sample if ch.isalpha())
    digits = sum(1 for ch in sample if ch.isdigit())
    alnum = sum(1 for ch in sample if ch.isalnum())
    slash_count = sample.count("/")
    word_like = re.findall(r"[A-Za-z]{3,}", sample)

    if alnum > 0 and (alpha / max(alnum, 1)) < 0.18:
        return True
    if slash_count > max(40, int(total_chars * 0.06)) and alpha < digits:
        return True
    if len(re.findall(r"\S+", sample)) >= 100 and len(word_like) < 10:
        return True
    if re.search(r"(?:i255/){2,}", sample):
        return True
    return False


def extract_text_with_ocr_fallback(pdf_path: Path) -> Tuple[str, Dict[str, Any]]:
    base_text = extract_text_from_pdf(pdf_path)
    warnings: List[str] = []
    if base_text.strip() and not _looks_like_garbled_pdf_text(base_text):
        return base_text, {"method": "pypdf", "ocr_used": False, "warnings": []}
    if base_text.strip():
        warnings.append("Primary PDF text looked garbled; OCR fallback attempted.")

    ocr_text_parts: List[str] = []
    try:
        import pytesseract  # type: ignore
        import pypdfium2 as pdfium  # type: ignore
    except Exception as e:
        warnings.append(f"OCR dependencies unavailable: {e}")
        return "", {"method": "none", "ocr_used": False, "warnings": warnings}

    try:
        pdf = pdfium.PdfDocument(str(pdf_path))
        for i in range(len(pdf)):
            page = pdf[i]
            pil_img = page.render(scale=2).to_pil()
            txt = pytesseract.image_to_string(pil_img) or ""
            if txt.strip():
                ocr_text_parts.append(txt)
        try:
            pdf.close()
        except Exception:
            pass
    except Exception as e:
        warnings.append(f"OCR render/recognition failed: {e}")
        return "", {"method": "none", "ocr_used": False, "warnings": warnings}

    text = "\n".join(ocr_text_parts).strip()
    if not text:
        warnings.append("OCR completed but no text was recovered.")
        return "", {"method": "ocr", "ocr_used": True, "warnings": warnings}
    return text, {"method": "ocr", "ocr_used": True, "warnings": warnings}


def to_float(value: Any) -> Optional[float]:
    if value is None:
        return None
    if isinstance(value, (int, float)):
        return float(value)
    m = re.search(r"\d+(?:\.\d+)?", str(value))
    if not m:
        return None
    try:
        return float(m.group(0))
    except ValueError:
        return None


def slugify(text: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9]+", "-", (text or "").strip().lower()).strip("-")
    return s or "unknown"


def normalize_course_code(raw: str) -> str:
    if not raw:
        return ""
    txt = re.sub(r"\s+", " ", str(raw).strip().upper())
    m = COURSE_TOKEN_RE.search(txt)
    if not m:
        return txt
    subj = m.group("subject").upper()
    num = m.group("number").upper()
    joiner = "&" if "&" in (m.group("joiner") or "") else " "
    return f"{subj}{joiner}{num}"


def course_key(code: str) -> str:
    return re.sub(r"[^A-Z0-9]", "", (code or "").upper())


def course_parts(code: str) -> Tuple[Optional[str], Optional[str], bool]:
    n = normalize_course_code(code)
    m = COURSE_TOKEN_RE.search(n)
    if not m:
        return None, None, False
    return m.group("subject").upper(), m.group("number").upper(), "&" in n


def extract_credits_from_line(line: str) -> Optional[float]:
    m = CREDITS_RE.search(line)
    if m:
        try:
            return float(m.group("credits"))
        except ValueError:
            return None
    nums = [float(x) for x in re.findall(r"\b\d+(?:\.\d+)?\b", line)]
    for n in reversed(nums):
        if 0.5 <= n <= 20:
            return float(n)
    return None


def extract_item_number(line: str) -> Optional[str]:
    m = ITEM_NUMBER_RE.search(line)
    if m:
        return m.group("num")
    lower = line.lower()
    if "crn" in lower or "class #" in lower or "class number" in lower or "item" in lower:
        m2 = CRN_RE.search(line)
        if m2:
            return m2.group("num")
    return None


def extract_courses_from_line(line: str) -> List[Dict[str, Any]]:
    out: List[Dict[str, Any]] = []
    for m in COURSE_TOKEN_RE.finditer(line.upper()):
        normalized = normalize_course_code(m.group(0))
        subject, catalog, has_amp = course_parts(normalized)
        if not subject or not catalog:
            continue
        out.append(
            {
                "course_code": normalized,
                "course_key": course_key(normalized),
                "subject": subject,
                "catalog_number": catalog,
                "has_ampersand": has_amp,
            }
        )
    return out


def parse_transcript_text(text: str) -> List[Dict[str, Any]]:
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    out: List[Dict[str, Any]] = []
    seen: set[Tuple[str, Optional[str], Optional[float], int]] = set()

    for idx, line in enumerate(lines, start=1):
        course_hits = extract_courses_from_line(line)
        if not course_hits:
            continue
        credits = extract_credits_from_line(line)
        item_number = extract_item_number(line)
        for hit in course_hits:
            key = (hit["course_key"], item_number, credits, idx)
            if key in seen:
                continue
            seen.add(key)
            out.append(
                {
                    **hit,
                    "credits": credits,
                    "item_number": item_number,
                    "line_no": idx,
                    "source_line": line[:260],
                }
            )

    dedup: Dict[Tuple[str, Optional[str]], Dict[str, Any]] = {}
    for row in out:
        dkey = (row["course_key"], row.get("item_number"))
        if dkey not in dedup:
            dedup[dkey] = row
            continue
        prev = dedup[dkey]
        if prev.get("credits") is None and row.get("credits") is not None:
            dedup[dkey] = row
    return list(dedup.values())


def normalize_transcript_courses(courses: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    out: List[Dict[str, Any]] = []
    for row in courses:
        if not isinstance(row, dict):
            continue
        raw_course = str(row.get("course_code") or row.get("course") or "").strip()
        if not raw_course:
            continue
        normalized = normalize_course_code(raw_course)
        ck = course_key(normalized)
        if not ck:
            continue
        subject, catalog, has_amp = course_parts(normalized)
        out.append(
            {
                "course_code": normalized,
                "course_key": ck,
                "subject": subject,
                "catalog_number": catalog,
                "has_ampersand": has_amp,
                "credits": to_float(row.get("credits")),
                "item_number": str(row.get("item_number") or "").strip() or None,
                "source_line": row.get("source_line"),
                "line_no": row.get("line_no"),
            }
        )
    dedup: Dict[Tuple[str, Optional[str]], Dict[str, Any]] = {}
    for row in out:
        k = (row["course_key"], row.get("item_number"))
        if k not in dedup:
            dedup[k] = row
            continue
        prev = dedup[k]
        if prev.get("credits") is None and row.get("credits") is not None:
            dedup[k] = row
    return list(dedup.values())


def extract_course_items_from_lines(lines: List[str]) -> List[Dict[str, Any]]:
    required: Dict[str, Dict[str, Any]] = {}
    current_term_hint: Optional[str] = None
    for raw_line in lines:
        line = raw_line.strip()
        if not line:
            continue
        term_match = TERM_HEADER_RE.search(line)
        if term_match and len(line) <= 42:
            current_term_hint = term_match.group(1).upper()
            continue
        for hit in extract_courses_from_line(line):
            key = hit["course_key"]
            if key in required:
                continue
            required[key] = {
                "course_code": hit["course_code"],
                "course_key": key,
                "subject": hit["subject"],
                "catalog_number": hit["catalog_number"],
                "has_ampersand": hit["has_ampersand"],
                "credits": extract_credits_from_line(line),
                "item_number": extract_item_number(line),
                "term_hint": current_term_hint,
                "source_line": line[:260],
            }
    return list(required.values())


def guess_program_name(text: str, fallback: str) -> str:
    lines = [ln.strip() for ln in text.splitlines()[:40] if ln.strip()]
    if not lines:
        return fallback
    candidates = []
    for ln in lines:
        if len(ln) < 6:
            continue
        if re.fullmatch(r"\d+", ln):
            continue
        if "page" in ln.lower():
            continue
        candidates.append(ln)
    return max(candidates, key=len) if candidates else fallback


def guess_award(text: str) -> Optional[str]:
    m = re.search(r"\b(AAS-?T|AAS|AA|AS|BAS|Certificate|Cert)\b", text, re.IGNORECASE)
    return m.group(1) if m else None


def guess_total_credits(text: str) -> Optional[float]:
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


def normalize_program_doc(doc: Dict[str, Any]) -> Dict[str, Any]:
    program_name = str(
        doc.get("program_name")
        or doc.get("name")
        or doc.get("title")
        or doc.get("program")
        or "Unknown Program"
    ).strip()
    program_id = str(doc.get("program_id") or slugify(program_name))

    required_input: List[Any] = []
    for key in ("required_courses", "required", "courses"):
        if isinstance(doc.get(key), list):
            required_input.extend(doc[key])

    if isinstance(doc.get("terms"), list):
        for block in doc["terms"]:
            if not isinstance(block, dict):
                continue
            items = block.get("items")
            if isinstance(items, list):
                for item in items:
                    if isinstance(item, dict):
                        required_input.append({**item, "term_hint": block.get("term")})

    normalized_required: Dict[str, Dict[str, Any]] = {}
    for item in required_input:
        if isinstance(item, str):
            hit = extract_courses_from_line(item)
            if not hit:
                continue
            first = hit[0]
            normalized_required[first["course_key"]] = {
                **first,
                "credits": None,
                "item_number": None,
                "term_hint": None,
                "source_line": item[:260],
            }
            continue
        if not isinstance(item, dict):
            continue
        raw_course = str(item.get("course_code") or item.get("course") or item.get("code") or "").strip()
        if not raw_course:
            raw_line = str(item.get("raw") or item.get("source_line") or "")
            hits = extract_courses_from_line(raw_line)
            if not hits:
                continue
            raw_course = hits[0]["course_code"]
        normalized = normalize_course_code(raw_course)
        ck = course_key(normalized)
        subject, catalog, has_amp = course_parts(normalized)
        if not ck:
            continue
        normalized_required[ck] = {
            "course_code": normalized,
            "course_key": ck,
            "subject": subject,
            "catalog_number": catalog,
            "has_ampersand": has_amp,
            "credits": to_float(item.get("credits")),
            "item_number": str(item.get("item_number") or "").strip() or None,
            "term_hint": str(item.get("term_hint") or item.get("term") or "").strip() or None,
            "source_line": str(item.get("source_line") or item.get("raw") or "")[:260] or None,
        }

    return {
        "program_id": program_id,
        "program_name": program_name,
        "award": doc.get("award") or doc.get("credential_type"),
        "institution": doc.get("institution"),
        "total_credits_required": to_float(doc.get("total_credits_required") or doc.get("total_credits")),
        "required_courses": list(normalized_required.values()),
        "elective_groups": doc.get("elective_groups") if isinstance(doc.get("elective_groups"), list) else [],
        "notes": doc.get("notes") if isinstance(doc.get("notes"), list) else [],
        "source": doc.get("source") or doc.get("source_pdf") or "json_import",
    }


def normalize_program_from_pdf(text: str, source_pdf: str, fallback_name: str) -> Dict[str, Any]:
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    required_courses = extract_course_items_from_lines(lines)
    program_name = guess_program_name(text, fallback_name)
    notes = [
        ln[:240]
        for ln in lines
        if re.search(r"\b(prereq|prerequisite|minimum grade|application|transfer|sbctc|residency)\b", ln, re.IGNORECASE)
    ][:40]
    return {
        "program_id": slugify(program_name),
        "program_name": program_name,
        "award": guess_award(text),
        "institution": None,
        "total_credits_required": guess_total_credits(text),
        "required_courses": required_courses,
        "elective_groups": [],
        "notes": notes,
        "source": source_pdf,
    }


def normalize_transfer_rule(rule: Dict[str, Any], default_id: str) -> Dict[str, Any]:
    rtype = str(rule.get("type") or "").strip()
    out = {
        "id": str(rule.get("id") or default_id),
        "type": rtype,
        "description": str(rule.get("description") or "").strip() or None,
    }
    if rtype == "min_transfer_credits":
        out["min"] = float(rule.get("min") or rule.get("value") or 0)
    elif rtype == "requires_course":
        course = normalize_course_code(str(rule.get("course") or rule.get("course_code") or ""))
        out["course_code"] = course
        out["course_key"] = course_key(course)
    elif rtype == "any_of_courses":
        raw = rule.get("courses") if isinstance(rule.get("courses"), list) else []
        keys = []
        courses = []
        for c in raw:
            if not isinstance(c, str):
                continue
            n = normalize_course_code(c)
            k = course_key(n)
            if not k:
                continue
            courses.append(n)
            keys.append(k)
        out["choose"] = int(rule.get("choose") or rule.get("count") or 1)
        out["courses"] = courses
        out["course_keys"] = keys
    elif rtype == "min_courses_with_prefix":
        prefixes = [str(x).strip().upper() for x in (rule.get("prefixes") or []) if str(x).strip()]
        out["prefixes"] = prefixes
        out["min_count"] = int(rule.get("min_count") or rule.get("min") or 1)
    elif rtype == "min_courses_with_ampersand":
        out["min_count"] = int(rule.get("min_count") or rule.get("min") or 1)
    elif rtype == "requires_item_number":
        out["item_number"] = str(rule.get("item_number") or "").strip() or None
    elif rtype == "min_credits_in_prefixes":
        prefixes = [str(x).strip().upper() for x in (rule.get("prefixes") or []) if str(x).strip()]
        out["prefixes"] = prefixes
        out["min"] = float(rule.get("min") or 0)
    elif rtype == "max_transfer_credits":
        out["max"] = float(rule.get("max") or rule.get("value") or 0)
    elif rtype in {"disallow_courses", "admin_approval_if_missing_courses", "hard_block_if_missing_courses"}:
        raw = rule.get("courses") if isinstance(rule.get("courses"), list) else []
        single_course = str(rule.get("course") or rule.get("course_code") or "").strip()
        if single_course:
            raw.append(single_course)
        raw_keys = [str(x).strip() for x in (rule.get("course_keys") or []) if str(x).strip()]
        course_codes: List[str] = []
        course_keys: List[str] = []
        for c in raw:
            if not isinstance(c, str):
                continue
            normalized = normalize_course_code(c)
            ckey = course_key(normalized)
            if not ckey:
                continue
            course_codes.append(normalized)
            course_keys.append(ckey)
        for key in raw_keys:
            if key not in course_keys:
                course_keys.append(key)
        out["courses"] = course_codes
        out["course_keys"] = course_keys
        out["min_missing"] = int(rule.get("min_missing") or rule.get("min") or 1)
    return out


def normalize_transfer_rules(doc: Dict[str, Any]) -> Dict[str, Any]:
    out = {"equivalencies": [], "sbctc_mandates": [], "institution_mandates": {}}
    if isinstance(doc.get("equivalencies"), list):
        for i, e in enumerate(doc["equivalencies"], start=1):
            if not isinstance(e, dict):
                continue
            f = normalize_course_code(str(e.get("from") or e.get("source") or ""))
            t = normalize_course_code(str(e.get("to") or e.get("target") or ""))
            if not f or not t:
                continue
            out["equivalencies"].append(
                {
                    "id": str(e.get("id") or f"equiv_{i}"),
                    "from": f,
                    "to": t,
                    "from_key": course_key(f),
                    "to_key": course_key(t),
                }
            )
    raw_sbctc: List[Dict[str, Any]] = []
    if isinstance(doc.get("sbctc_mandates"), list):
        raw_sbctc.extend([x for x in doc["sbctc_mandates"] if isinstance(x, dict)])
    if isinstance(doc.get("sbctc"), dict) and isinstance(doc["sbctc"].get("rules"), list):
        raw_sbctc.extend([x for x in doc["sbctc"]["rules"] if isinstance(x, dict)])
    for i, rule in enumerate(raw_sbctc, start=1):
        out["sbctc_mandates"].append(normalize_transfer_rule(rule, f"sbctc_{i}"))
    inst_out: Dict[str, List[Dict[str, Any]]] = {}
    if isinstance(doc.get("institution_mandates"), dict):
        for inst, rules in doc["institution_mandates"].items():
            if not isinstance(rules, list):
                continue
            rset = [normalize_transfer_rule(r, f"{slugify(str(inst))}_{i}") for i, r in enumerate(rules, start=1) if isinstance(r, dict)]
            if rset:
                inst_out[str(inst)] = rset
    if isinstance(doc.get("institutions"), list):
        for entry in doc["institutions"]:
            if not isinstance(entry, dict):
                continue
            inst_name = str(entry.get("institution") or entry.get("name") or "").strip()
            if not inst_name:
                continue
            reqs = entry.get("requirements") if isinstance(entry.get("requirements"), list) else []
            inst_out.setdefault(inst_name, [])
            for i, rule in enumerate(reqs, start=1):
                if isinstance(rule, dict):
                    inst_out[inst_name].append(normalize_transfer_rule(rule, f"{slugify(inst_name)}_{i}"))
    out["institution_mandates"] = inst_out
    return out


def equivalency_graph(rules: Dict[str, Any]) -> Dict[str, set[str]]:
    graph: Dict[str, set[str]] = defaultdict(set)
    for eq in rules.get("equivalencies", []):
        fk = eq.get("from_key")
        tk = eq.get("to_key")
        if not fk or not tk:
            continue
        graph[fk].add(tk)
        graph[tk].add(fk)
    return graph


def expand_key_set(keys: set[str], graph: Dict[str, set[str]]) -> set[str]:
    out = set(keys)
    queue = list(keys)
    while queue:
        k = queue.pop()
        for n in graph.get(k, set()):
            if n in out:
                continue
            out.add(n)
            queue.append(n)
    return out


def build_course_key_index(course_index_rows: List[Dict[str, Any]]) -> Dict[str, Dict[str, Any]]:
    key_index: Dict[str, Dict[str, Any]] = {}
    for row in course_index_rows:
        code = normalize_course_code(str(row.get("course") or ""))
        ckey = course_key(code)
        if not ckey:
            continue
        entry = key_index.setdefault(
            ckey,
            {"course_key": ckey, "course_code": code, "titles": Counter(), "credits": Counter(), "terms": set(), "term_seasons": set(), "raw_count": 0},
        )
        entry["raw_count"] += 1
        title = str(row.get("title") or "").strip()
        if title:
            entry["titles"][title] += 1
        cr = to_float(row.get("credits"))
        if cr is not None:
            entry["credits"][cr] += 1
        term = str(row.get("term") or "").upper()
        if term:
            entry["terms"].add(term)
            for season in SEASON_ORDER:
                if season in term:
                    entry["term_seasons"].add(season)
    out: Dict[str, Dict[str, Any]] = {}
    for key, val in key_index.items():
        top_title = val["titles"].most_common(1)[0][0] if val["titles"] else None
        credits_guess = float(val["credits"].most_common(1)[0][0]) if val["credits"] else None
        out[key] = {
            "course_key": key,
            "course_code": val["course_code"],
            "title": top_title,
            "credits_guess": credits_guess,
            "terms": sorted(list(val["terms"])),
            "term_seasons": sorted(list(val["term_seasons"])),
            "raw_count": val["raw_count"],
        }
    return out


def evaluate_rule(
    rule: Dict[str, Any],
    course_rows: List[Dict[str, Any]],
    expanded_keys: set[str],
    total_credits: float,
) -> Dict[str, Any]:
    rtype = rule.get("type")
    out = {
        "id": rule.get("id"),
        "type": rtype,
        "description": rule.get("description"),
        "ok": False,
        "need": None,
        "have": None,
    }
    prefix_count = Counter([str(r.get("subject") or "").upper() for r in course_rows if r.get("subject")])
    amp_count = sum(1 for r in course_rows if r.get("has_ampersand"))
    item_numbers = {str(r.get("item_number")) for r in course_rows if r.get("item_number")}

    if rtype == "min_transfer_credits":
        need = float(rule.get("min") or 0)
        out["need"] = need
        out["have"] = total_credits
        out["ok"] = total_credits >= need
        return out
    if rtype == "requires_course":
        key = str(rule.get("course_key") or "")
        out["need"] = rule.get("course_code") or key
        out["have"] = key in expanded_keys
        out["ok"] = key in expanded_keys
        return out
    if rtype == "any_of_courses":
        keys = [str(x) for x in (rule.get("course_keys") or [])]
        choose = int(rule.get("choose") or 1)
        hits = [k for k in keys if k in expanded_keys]
        out["need"] = choose
        out["have"] = len(hits)
        out["hits"] = hits
        out["ok"] = len(hits) >= choose
        return out
    if rtype == "min_courses_with_prefix":
        prefixes = [str(x).upper() for x in (rule.get("prefixes") or [])]
        need = int(rule.get("min_count") or 1)
        have = sum(prefix_count.get(p, 0) for p in prefixes)
        out["need"] = need
        out["have"] = have
        out["prefixes"] = prefixes
        out["ok"] = have >= need
        return out
    if rtype == "min_courses_with_ampersand":
        need = int(rule.get("min_count") or 1)
        out["need"] = need
        out["have"] = amp_count
        out["ok"] = amp_count >= need
        return out
    if rtype == "requires_item_number":
        required_item = rule.get("item_number")
        if required_item:
            out["need"] = required_item
            out["have"] = required_item in item_numbers
            out["ok"] = required_item in item_numbers
        else:
            out["need"] = "any item number"
            out["have"] = len(item_numbers)
            out["ok"] = len(item_numbers) > 0
        return out
    if rtype == "min_credits_in_prefixes":
        prefixes = [str(x).upper() for x in (rule.get("prefixes") or [])]
        need = float(rule.get("min") or 0)
        have = 0.0
        for row in course_rows:
            prefix = str(row.get("subject") or "").upper()
            if prefix not in prefixes:
                continue
            have += float(row.get("credits") or 0)
        out["need"] = need
        out["have"] = round(have, 3)
        out["prefixes"] = prefixes
        out["ok"] = have >= need
        return out
    if rtype == "max_transfer_credits":
        limit = float(rule.get("max") or 0)
        out["need"] = limit
        out["have"] = total_credits
        out["ok"] = total_credits <= limit
        if not out["ok"]:
            out["hard_block"] = True
        return out
    if rtype == "disallow_courses":
        keys = [str(x) for x in (rule.get("course_keys") or []) if str(x)]
        hits = [k for k in keys if k in expanded_keys]
        out["need"] = "no listed disallowed courses"
        out["have"] = len(hits)
        out["hits"] = hits
        out["ok"] = len(hits) == 0
        if hits:
            out["hard_block"] = True
        return out
    if rtype == "admin_approval_if_missing_courses":
        keys = [str(x) for x in (rule.get("course_keys") or []) if str(x)]
        min_missing = int(rule.get("min_missing") or 1)
        missing = [k for k in keys if k not in expanded_keys]
        requires_approval = len(missing) >= min_missing and len(keys) > 0
        out["need"] = f"approval if missing >= {min_missing}"
        out["have"] = len(missing)
        out["missing"] = missing
        out["ok"] = not requires_approval
        if requires_approval:
            out["approval_required"] = True
        return out
    if rtype == "hard_block_if_missing_courses":
        keys = [str(x) for x in (rule.get("course_keys") or []) if str(x)]
        min_missing = int(rule.get("min_missing") or 1)
        missing = [k for k in keys if k not in expanded_keys]
        hard_block = len(missing) >= min_missing and len(keys) > 0
        out["need"] = f"missing < {min_missing}"
        out["have"] = len(missing)
        out["missing"] = missing
        out["ok"] = not hard_block
        if hard_block:
            out["hard_block"] = True
        return out
    out["need"] = "supported rule type"
    out["have"] = "unknown"
    out["error"] = f"Unsupported rule type: {rtype}"
    return out


def suggest_programs(
    transcript_courses: List[Dict[str, Any]],
    programs: List[Dict[str, Any]],
    rules: Dict[str, Any],
    limit: int,
) -> List[Dict[str, Any]]:
    if not transcript_courses or not programs:
        return []
    keys = {r.get("course_key") for r in transcript_courses if r.get("course_key")}
    graph = equivalency_graph(rules)
    expanded = expand_key_set(set(keys), graph)
    suggestions: List[Dict[str, Any]] = []
    for p in programs:
        required = p.get("required_courses") or []
        required_keys = [str(x.get("course_key")) for x in required if isinstance(x, dict) and x.get("course_key")]
        if not required_keys:
            continue
        matched = [k for k in required_keys if k in expanded]
        ratio = len(matched) / max(len(required_keys), 1)
        missing_preview = []
        for item in required:
            if not isinstance(item, dict):
                continue
            if item.get("course_key") in expanded:
                continue
            missing_preview.append(item.get("course_code") or item.get("course_key"))
            if len(missing_preview) >= 6:
                break
        suggestions.append(
            {
                "program_id": p.get("program_id"),
                "program_name": p.get("program_name"),
                "award": p.get("award"),
                "match_ratio": round(ratio, 4),
                "matched_required": len(matched),
                "required_total": len(required_keys),
                "remaining_required": max(len(required_keys) - len(matched), 0),
                "missing_preview": missing_preview,
            }
        )
    suggestions.sort(key=lambda x: (-x["match_ratio"], x["remaining_required"], x["program_name"] or ""))
    return suggestions[: max(1, min(limit, 20))]


def term_from_string(value: str) -> Tuple[str, int]:
    t = (value or "").strip().upper()
    m = re.search(r"(WINTER|SPRING|SUMMER|FALL)\s+(\d{4})", t)
    if m:
        return m.group(1), int(m.group(2))
    now = datetime.now()
    if now.month <= 3:
        season = "WINTER"
    elif now.month <= 6:
        season = "SPRING"
    elif now.month <= 9:
        season = "SUMMER"
    else:
        season = "FALL"
    return season, now.year


def next_term(season: str, year: int) -> Tuple[str, int]:
    try:
        idx = SEASON_ORDER.index(season)
    except ValueError:
        return "WINTER", year + 1
    if idx == len(SEASON_ORDER) - 1:
        return "WINTER", year + 1
    return SEASON_ORDER[idx + 1], year


def plan_terms(
    missing_courses: List[Dict[str, Any]],
    begin_term: str,
    max_credits_per_term: float,
    horizon_terms: int,
    catalog_by_key: Dict[str, Dict[str, Any]],
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    season, year = term_from_string(begin_term)
    work = []
    for item in missing_courses:
        ckey = item.get("course_key")
        if not ckey:
            continue
        catalog = catalog_by_key.get(ckey, {})
        credits = to_float(item.get("credits"))
        if credits is None:
            credits = to_float(catalog.get("credits_guess"))
        if credits is None:
            credits = 5.0
        term_hint = str(item.get("term_hint") or "").upper()
        term_hint_season = None
        for ss in SEASON_ORDER:
            if ss in term_hint:
                term_hint_season = ss
                break
        work.append(
            {
                **item,
                "credits": credits,
                "availability_seasons": list(catalog.get("term_seasons") or []),
                "term_hint_season": term_hint_season,
                "planned": False,
            }
        )

    work.sort(
        key=lambda x: (
            0 if x.get("term_hint_season") else 1,
            0 if x.get("availability_seasons") else 1,
            x.get("course_code") or "",
        )
    )

    pathway: List[Dict[str, Any]] = []
    for _ in range(max(1, horizon_terms)):
        term_label = f"{season} {year}"
        remaining_credit_cap = max_credits_per_term
        term_courses: List[Dict[str, Any]] = []
        for item in work:
            if item["planned"]:
                continue
            credits = float(item.get("credits") or 5.0)
            availability = [str(x).upper() for x in (item.get("availability_seasons") or [])]
            term_hint = item.get("term_hint_season")
            if term_hint and term_hint != season and len(work) > 2:
                continue
            if availability and season not in availability and len(work) > 2:
                continue
            if credits > remaining_credit_cap and term_courses:
                continue
            term_courses.append(
                {
                    "course_code": item.get("course_code"),
                    "course_key": item.get("course_key"),
                    "credits": credits,
                    "term_hint": item.get("term_hint"),
                    "availability_seasons": availability,
                    "item_number": item.get("item_number"),
                }
            )
            item["planned"] = True
            remaining_credit_cap -= credits
            if remaining_credit_cap < 1.0:
                break
        if not term_courses:
            for item in work:
                if item["planned"]:
                    continue
                credits = float(item.get("credits") or 5.0)
                term_courses.append(
                    {
                        "course_code": item.get("course_code"),
                        "course_key": item.get("course_key"),
                        "credits": credits,
                        "term_hint": item.get("term_hint"),
                        "availability_seasons": item.get("availability_seasons") or [],
                        "item_number": item.get("item_number"),
                    }
                )
                item["planned"] = True
                break
        if term_courses:
            pathway.append(
                {
                    "term": term_label,
                    "planned_credits": round(sum(float(c.get("credits") or 0) for c in term_courses), 3),
                    "courses": term_courses,
                }
            )
        season, year = next_term(season, year)
        if all(x["planned"] for x in work):
            break
    remaining = [
        {
            "course_code": x.get("course_code"),
            "course_key": x.get("course_key"),
            "credits": x.get("credits"),
            "term_hint": x.get("term_hint"),
            "item_number": x.get("item_number"),
        }
        for x in work
        if not x["planned"]
    ]
    return pathway, remaining


def estimate_pace_scenarios(
    remaining_credits: float,
    tuition_per_credit: Optional[float],
    fees_per_term: float,
    books_per_term: float,
) -> Dict[str, Dict[str, Any]]:
    pace_credit_targets = {"full_time": 15.0, "part_time": 8.0, "casual": 4.0}
    out: Dict[str, Dict[str, Any]] = {}
    for mode, credits_per_term in pace_credit_targets.items():
        terms = int(math.ceil((remaining_credits or 0.0) / credits_per_term)) if remaining_credits > 0 else 0
        tuition_est = None
        if tuition_per_credit is not None:
            tuition_est = round((remaining_credits * tuition_per_credit) + (terms * (fees_per_term + books_per_term)), 2)
        out[mode] = {
            "credits_per_term": credits_per_term,
            "estimated_terms": terms,
            "estimated_tuition_total": tuition_est,
            "estimated_fees_books_total": round(terms * (fees_per_term + books_per_term), 2),
        }
    return out


def extract_regex_findings(text: str, source_id: str, source_title: str, max_per_pattern: int = 200) -> List[Dict[str, Any]]:
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    findings: List[Dict[str, Any]] = []
    pattern_counts = defaultdict(int)
    for line_no, line in enumerate(lines, start=1):
        for pname, pattern in REGEX_PATTERNS.items():
            if pattern_counts[pname] >= max_per_pattern:
                continue
            for m in pattern.finditer(line):
                findings.append(
                    {
                        "id": f"{source_id}:{pname}:{line_no}:{m.start()}",
                        "source_id": source_id,
                        "source_title": source_title,
                        "pattern": pname,
                        "match": m.group(0),
                        "line_no": line_no,
                        "text": line[:300],
                    }
                )
                pattern_counts[pname] += 1
                if pattern_counts[pname] >= max_per_pattern:
                    break
    return findings


def build_regex_corpus_records(
    programs: List[Dict[str, Any]],
    course_rows: List[Dict[str, Any]],
) -> List[Dict[str, Any]]:
    records: List[Dict[str, Any]] = []
    for p in programs:
        pname = str(p.get("program_name") or p.get("program_id") or "program")
        psource = str(p.get("source") or pname)
        text_parts: List[str] = []
        for r in p.get("required_courses") or []:
            if isinstance(r, dict):
                bits = [str(r.get("course_code") or ""), str(r.get("source_line") or ""), str(r.get("term_hint") or "")]
                text_parts.append(" ".join([x for x in bits if x]).strip())
        for note in p.get("notes") or []:
            if isinstance(note, str):
                text_parts.append(note)
        findings = extract_regex_findings("\n".join(text_parts), source_id=f"program:{p.get('program_id')}", source_title=pname)
        records.extend(findings)
        # Include a lightweight source summary record for keyword search.
        records.append(
            {
                "id": f"program-summary:{p.get('program_id')}",
                "source_id": f"program:{p.get('program_id')}",
                "source_title": pname,
                "pattern": "summary",
                "match": p.get("award") or "",
                "line_no": 0,
                "text": f"Program {pname} requires {len(p.get('required_courses') or [])} courses. Source: {psource}",
            }
        )

    for idx, row in enumerate(course_rows):
        course = str(row.get("course") or "")
        term = str(row.get("term") or "")
        title = str(row.get("title") or "")
        ctx = " ".join(row.get("raw_context") or [])
        blob = "\n".join([course, title, term, ctx]).strip()
        if not blob:
            continue
        source_id = f"schedule:{idx}"
        records.extend(extract_regex_findings(blob, source_id=source_id, source_title=f"{course} {term}"))
    return records


def regex_search(records: List[Dict[str, Any]], query: str, k: int = 25) -> List[Dict[str, Any]]:
    q_terms = [w for w in re.split(r"\s+", query.lower().strip()) if w]
    if not q_terms:
        return []
    scored: List[Tuple[int, Dict[str, Any]]] = []
    for rec in records:
        hay = f"{rec.get('source_title','')} {rec.get('pattern','')} {rec.get('match','')} {rec.get('text','')}".lower()
        score = sum(1 for w in q_terms if w in hay)
        if score > 0:
            scored.append((score, rec))
    scored.sort(key=lambda x: x[0], reverse=True)
    return [r for _, r in scored[: max(1, min(k, 200))]]


def _text_from_non_pdf(path: Path) -> str:
    raw = path.read_text(encoding="utf-8", errors="ignore")
    if not raw.strip():
        return ""
    if path.suffix.lower() == ".json":
        try:
            payload = json.loads(raw)
            return json.dumps(payload, ensure_ascii=False, indent=2)
        except Exception:
            return raw
    return raw


def build_regex_corpus_from_documents(
    source_paths: List[Path],
    max_chars_per_doc: int = 400_000,
) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    records: List[Dict[str, Any]] = []
    stats: Dict[str, Any] = {
        "documents_seen": 0,
        "documents_indexed": 0,
        "documents_failed": 0,
        "ocr_documents": 0,
        "warnings": [],
    }
    for path in source_paths:
        if not path.exists() or not path.is_file():
            continue
        stats["documents_seen"] += 1
        meta: Dict[str, Any] = {"method": "text", "ocr_used": False, "warnings": []}
        try:
            if path.suffix.lower() == ".pdf":
                text, meta = extract_text_with_ocr_fallback(path)
            else:
                text = _text_from_non_pdf(path)
        except Exception as e:
            stats["documents_failed"] += 1
            stats["warnings"].append(f"{path}: {e}")
            continue

        if meta.get("ocr_used"):
            stats["ocr_documents"] += 1
        if meta.get("warnings"):
            for w in meta["warnings"][:4]:
                stats["warnings"].append(f"{path}: {w}")

        text = (text or "").strip()
        if not text:
            continue
        if len(text) > max_chars_per_doc:
            text = text[:max_chars_per_doc]

        sid = hashlib.sha1(str(path).encode("utf-8")).hexdigest()[:14]
        source_id = f"doc:{sid}"
        source_title = path.name
        findings = extract_regex_findings(text, source_id=source_id, source_title=source_title)
        for rec in findings:
            rec["source_path"] = str(path)
            rec["extract_method"] = meta.get("method")
            rec["ocr_used"] = bool(meta.get("ocr_used"))
        records.extend(findings)
        records.append(
            {
                "id": f"{source_id}:summary",
                "source_id": source_id,
                "source_title": source_title,
                "source_path": str(path),
                "pattern": "summary",
                "match": "",
                "line_no": 0,
                "text": f"Indexed document {path.name} ({path.suffix.lower() or 'unknown'}) with method={meta.get('method')}.",
                "extract_method": meta.get("method"),
                "ocr_used": bool(meta.get("ocr_used")),
            }
        )
        stats["documents_indexed"] += 1

    if len(stats["warnings"]) > 40:
        stats["warnings"] = stats["warnings"][:40]
    return records, stats
