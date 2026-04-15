Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Root = project folder (scripts is inside it)
$Root = Split-Path -Parent $PSScriptRoot

function Backup-File([string]$Path) {
  if (Test-Path $Path) {
    $ts = Get-Date -Format "yyyyMMdd_HHmmss"
    Copy-Item $Path "$Path.bak_$ts" -Force
  }
}

function Write-Utf8([string]$Path, [string]$Content) {
  $dir = Split-Path -Parent $Path
  if ($dir -and !(Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  Set-Content -Path $Path -Value $Content -Encoding UTF8
}

# ----------------------------
#  A) Ensure folders
# ----------------------------
New-Item -ItemType Directory -Force -Path (Join-Path $Root "tools") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Root "scripts") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Root "data\baseline") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Root "snapshots\audit\exports") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Root "patches") | Out-Null

# ----------------------------
#  B) Write tools\build_schedule_offerings_sqlite.py (creates SQLite from schedules JSON)
# ----------------------------
$ToolPath = Join-Path $Root "tools\build_schedule_offerings_sqlite.py"
$ToolContent = @'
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
INSTR_RE = re.compile(r"\b([A-Z]{5,12}[A-Z0-9]{0,4})\b")  # heuristic instructor code tokens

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
Backup-File $ToolPath
Write-Utf8 $ToolPath $ToolContent
Write-Host "Wrote: $ToolPath"

# ----------------------------
#  C) Patch advisor-ui (App.tsx + index.css + ensure main.tsx imports index.css)
# ----------------------------
$AppTsx = Join-Path $Root "advisor-ui\src\App.tsx"
$IndexCss = Join-Path $Root "advisor-ui\src\index.css"
$MainTsx = Join-Path $Root "advisor-ui\src\main.tsx"

if (!(Test-Path $AppTsx)) { throw "Missing $AppTsx" }
if (!(Test-Path $MainTsx)) { throw "Missing $MainTsx" }

Backup-File $AppTsx
Backup-File $IndexCss
Backup-File $MainTsx

$NewCss = @'
:root {
  --bg: #0b0f19;
  --panel: #0f172a;
  --panel2: #111c33;
  --text: #e5e7eb;
  --muted: #9ca3af;
  --border: rgba(255,255,255,0.10);
  --accent: #60a5fa;
}

html, body, #root {
  height: 100%;
  margin: 0;
  background: var(--bg);
  color: var(--text);
  font-family: ui-sans-serif, system-ui, -apple-system, Segoe UI, Roboto, Arial;
}

button, input, select {
  font: inherit;
}

input, select {
  background: var(--panel2);
  color: var(--text);
  border: 1px solid var(--border);
  border-radius: 12px;
  padding: 10px 12px;
  outline: none;
}

input:focus, select:focus {
  border-color: rgba(96,165,250,0.55);
  box-shadow: 0 0 0 3px rgba(96,165,250,0.15);
}

.btn {
  background: var(--panel2);
  color: var(--text);
  border: 1px solid var(--border);
  border-radius: 12px;
  padding: 10px 12px;
  cursor: pointer;
}

.btn:hover { border-color: rgba(96,165,250,0.45); }

.btnPrimary {
  background: rgba(96,165,250,0.18);
  border-color: rgba(96,165,250,0.35);
}

.card {
  background: var(--panel);
  border: 1px solid var(--border);
  border-radius: 18px;
}

.hr {
  border-top: 1px solid var(--border);
}

.muted { color: var(--muted); }
.small { font-size: 12px; }
.code { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
'@
Write-Utf8 $IndexCss $NewCss
Write-Host "Wrote: $IndexCss"

$NewAppTsx = @'
import { useEffect, useMemo, useRef, useState } from "react";

type Msg = { role: "user" | "assistant"; content: string };

type Offering = {
  term?: string | null;
  course_code?: string | null;
  course?: string | null;
  title?: string | null;
  credits?: number | null;
  status?: string | null;
  delivery?: string | null;
  instructor?: string | null;
  source_pdf?: string | null;
  raw_context?: string[] | string | null;
};

type Transferable = { course: string; credits: number; status?: string };

type ProgramRule =
  | { id: string; type: "min_total_credits"; min: number }
  | { id: string; type: "requires_course"; course: string }
  | { id: string; type: "any_of"; count: number; courses: string[] }
  | { id: string; type: "min_credits_in_prefixes"; min: number; prefixes: string[] };

type ProgramRulesDoc = {
  program_id: string;
  program_name: string;
  term_effective?: string;
  requirements: ProgramRule[];
};

function normCourse(code: string): string {
  const s = (code || "").trim().toUpperCase().replace(/\s+/g, " ");
  return s.replace(/([A-Z]{2,6})\s+(\d{3}[A-Z]?)/g, "$1 $2");
}

function coursePrefix(code: string): string {
  const s = normCourse(code);
  const m = s.match(/^([A-Z]{2,6})/);
  return m ? m[1] : "";
}

function sumCredits(items: Transferable[]): number {
  let t = 0;
  for (const x of items) t += Number(x.credits || 0);
  return Math.round(t * 1000) / 1000;
}

function evaluateRules(rules: ProgramRulesDoc, transferables: Transferable[]) {
  const taken = new Map<string, number>();
  for (const t of transferables) {
    const c = normCourse(t.course);
    taken.set(c, (taken.get(c) || 0) + Number(t.credits || 0));
  }

  const total = sumCredits(transferables);
  const satisfied: string[] = [];
  const missing: any[] = [];

  for (const r of rules.requirements) {
    if (r.type === "min_total_credits") {
      if (total >= r.min) satisfied.push(r.id);
      else missing.push({ id: r.id, need: r.min, have: total });
    }

    if (r.type === "requires_course") {
      const c = normCourse(r.course);
      if (taken.has(c)) satisfied.push(r.id);
      else missing.push({ id: r.id, need: c, have: null });
    }

    if (r.type === "any_of") {
      let count = 0;
      const hits: string[] = [];
      for (const c0 of r.courses) {
        const c = normCourse(c0);
        if (taken.has(c)) {
          count += 1;
          hits.push(c);
        }
      }
      if (count >= r.count) satisfied.push(r.id);
      else missing.push({ id: r.id, need: r.count, have: count, hits });
    }

    if (r.type === "min_credits_in_prefixes") {
      const prefixes = new Set(r.prefixes.map((p) => (p || "").trim().toUpperCase()));
      let have = 0;
      for (const t of transferables) {
        const pref = coursePrefix(t.course);
        if (prefixes.has(pref)) have += Number(t.credits || 0);
      }
      have = Math.round(have * 1000) / 1000;
      if (have >= r.min) satisfied.push(r.id);
      else missing.push({ id: r.id, need: r.min, have, prefixes: [...prefixes] });
    }
  }

  return { satisfied, missing, total_credits: total };
}

function transferablesFromExport(exportObj: any): Transferable[] {
  const rows: any[] = exportObj?.rows || exportObj?.grids?.[0]?.rows || [];
  if (!Array.isArray(rows)) return [];

  const pick = (row: any, keys: string[]) => {
    for (const k of keys) {
      if (row && Object.prototype.hasOwnProperty.call(row, k) && String(row[k]).trim() !== "") return row[k];
    }
    return null;
  };

  const out: Transferable[] = [];
  for (const r of rows) {
    const course =
      pick(r, ["Equivalent Course", "Equivalent course", "Course", "Course ID", "Course Code", "Subject", "Incoming Course"]) ??
      "";

    const credits =
      pick(r, ["Units", "Units Taken", "Credits", "Unit", "Units Attempted"]) ??
      pick(r, ["col_5", "col_6"]) ??
      "";

    const status = pick(r, ["Status", "Course Status", "Transfer Status"]) ?? undefined;

    const c = normCourse(String(course));
    const cr = Number(String(credits).replace(/[^\d.]+/g, "")) || 0;

    if (c && cr > 0) out.push({ course: c, credits: cr, status: status ? String(status) : undefined });
  }

  const dedup = new Map<string, Transferable>();
  for (const t of out) {
    const k = `${t.course}|${t.credits}`;
    if (!dedup.has(k)) dedup.set(k, t);
  }
  return [...dedup.values()];
}

export default function App() {
  const apiBase = useMemo(() => "http://localhost:8000", []);
  const [tab, setTab] = useState<"intake" | "imports" | "offerings" | "chat" | "rules">("intake");

  // ---- Intake fields ----
  const careers = ["Undergraduate", "Baccalaureate", "Professional Technical"] as const;
  const institutions = [
    "Renton Technical College",
    "Highline College",
    "Green River College",
    "South Seattle College",
  ] as const;

  const terms = ["WINTER 2026","SPRING 2026","SUMMER 2026","FALL 2026","WINTER 2027"];
  const programTypes = ["Academic", "Professional Technical", "Baccalaureate"] as const;

  const [intake, setIntake] = useState({
    studentLabel: "",
    career: "Undergraduate",
    institution: "Renton Technical College",
    beginTerm: "SPRING 2026",
    programType: "Professional Technical",
    programName: "",
    planOrMajor: "",
  });

  // ---- Imports ----
  const [importSummary, setImportSummary] = useState<any>(null);
  const [transferables, setTransferables] = useState<Transferable[]>([]);

  async function loadJsonFile(file: File) {
    const txt = await file.text();
    return JSON.parse(txt);
  }

  // ---- Offerings search ----
  const [q, setQ] = useState("");
  const [filters, setFilters] = useState({ term: "", delivery: "", status: "", instructor: "" });
  const [offerings, setOfferings] = useState<Offering[]>([]);
  const [selected, setSelected] = useState<Offering | null>(null);
  const [loadingOfferings, setLoadingOfferings] = useState(false);
  const [err, setErr] = useState<string | null>(null);

  async function searchOfferings() {
    const query = q.trim();
    if (!query) return;
    setErr(null);
    setSelected(null);
    setLoadingOfferings(true);

    const urls = [
      `${apiBase}/offerings?q=${encodeURIComponent(query)}&limit=80`,
      `${apiBase}/courses?q=${encodeURIComponent(query)}&limit=80`,
    ];

    try {
      let data: any = null;
      let ok = false;

      for (const u of urls) {
        const r = await fetch(u);
        if (r.ok) {
          data = await r.json();
          ok = true;
          break;
        }
      }
      if (!ok) throw new Error("API did not return /offerings or /courses successfully.");

      const results: Offering[] = (data.results || []).map((x: any) => ({
        ...x,
        course_code: x.course_code ?? x.course,
      }));

      const f = results.filter((x) => {
        const t = (x.term || "").toString().toUpperCase();
        const d = (x.delivery || "").toString().toUpperCase();
        const s = (x.status || "").toString().toUpperCase();
        const i = (x.instructor || "").toString().toUpperCase();

        if (filters.term && !t.includes(filters.term.toUpperCase())) return false;
        if (filters.delivery && !d.includes(filters.delivery.toUpperCase())) return false;
        if (filters.status && !s.includes(filters.status.toUpperCase())) return false;
        if (filters.instructor && !i.includes(filters.instructor.toUpperCase())) return false;
        return true;
      });

      setOfferings(f);
    } catch (e: any) {
      setErr(String(e));
    } finally {
      setLoadingOfferings(false);
    }
  }

  // ---- Chat ----
  const [model, setModel] = useState("llama3.1:8b");
  const [includeSelected, setIncludeSelected] = useState(true);
  const [msgs, setMsgs] = useState<Msg[]>([
    { role: "assistant", content: "Advisor online. Use Intake/Imports/Rules to ground answers." },
  ]);
  const [input, setInput] = useState("");
  const [sending, setSending] = useState(false);
  const chatEndRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    chatEndRef.current?.scrollIntoView({ behavior: "smooth" });
  }, [msgs.length, tab]);

  async function sendChat() {
    const text = input.trim();
    if (!text) return;
    setInput("");
    setMsgs((m) => [...m, { role: "user", content: text }]);
    setSending(true);

    const context =
      includeSelected && selected
        ? `\n\n[Selected offering]\ncourse=${selected.course_code}\nterm=${selected.term}\ncredits=${selected.credits}\nstatus=${selected.status}\ndelivery=${selected.delivery}\ninstructor=${selected.instructor}\nsource=${selected.source_pdf}\n`
        : "";

    const payload = { message: text + context, model };

    try {
      const r = await fetch(`${apiBase}/chat`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
      });
      const data = await r.json();
      setMsgs((m) => [...m, { role: "assistant", content: data.reply ?? "(no reply)" }]);
    } catch (e: any) {
      setMsgs((m) => [...m, { role: "assistant", content: `Error: ${String(e)}` }]);
    } finally {
      setSending(false);
    }
  }

  // ---- Rules tab ----
  const [rulesDoc, setRulesDoc] = useState<ProgramRulesDoc | null>(null);
  const [rulesResult, setRulesResult] = useState<any>(null);

  function runRules() {
    if (!rulesDoc) return;
    const res = evaluateRules(rulesDoc, transferables);
    setRulesResult(res);
  }

  const Card: React.FC<{ children: any; style?: any }> = ({ children, style }) => (
    <div className="card" style={{ padding: 14, ...style }}>{children}</div>
  );

  return (
    <div style={{ height: "100%", display: "flex" }}>
      <div className="card" style={{ width: 300, margin: 16, padding: 14, display: "flex", flexDirection: "column", gap: 10 }}>
        <div style={{ fontSize: 16, fontWeight: 800 }}>2026 Academic Advisor</div>
        <div className="muted small">Baseline: schedules_2020_2021.json</div>

        <div className="hr" />

        <button className={"btn " + (tab === "intake" ? "btnPrimary" : "")} onClick={() => setTab("intake")}>Student Intake</button>
        <button className={"btn " + (tab === "imports" ? "btnPrimary" : "")} onClick={() => setTab("imports")}>Imports (PDF/JSON)</button>
        <button className={"btn " + (tab === "offerings" ? "btnPrimary" : "")} onClick={() => setTab("offerings")}>Offerings Search</button>
        <button className={"btn " + (tab === "rules" ? "btnPrimary" : "")} onClick={() => setTab("rules")}>Rules / Tests</button>
        <button className={"btn " + (tab === "chat" ? "btnPrimary" : "")} onClick={() => setTab("chat")}>Advisor Chat (Ollama)</button>

        <div style={{ flex: 1 }} />

        <div className="muted small">API: <span className="code">{apiBase}</span></div>
      </div>

      <div style={{ flex: 1, margin: 16, marginLeft: 0, display: "flex", flexDirection: "column", gap: 12 }}>
        {tab === "intake" && (
          <Card style={{ height: "calc(100vh - 32px)", overflow: "auto" }}>
            <div style={{ fontSize: 16, fontWeight: 800 }}>Student Intake</div>
            <div className="muted small" style={{ marginTop: 6 }}>Define advising context before imports, rules, and chat.</div>
            <div className="hr" style={{ margin: "12px 0" }} />

            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 12 }}>
              <div>
                <div className="muted small">Student label (optional)</div>
                <input value={intake.studentLabel} onChange={(e) => setIntake((x) => ({ ...x, studentLabel: e.target.value }))} placeholder="local label only" />
              </div>

              <div>
                <div className="muted small">Academic career</div>
                <select style={{ width: "100%" }} value={intake.career} onChange={(e) => setIntake((x) => ({ ...x, career: e.target.value }))}>
                  {careers.map((c) => (<option key={c} value={c}>{c}</option>))}
                </select>
              </div>

              <div>
                <div className="muted small">Institution</div>
                <select style={{ width: "100%" }} value={intake.institution} onChange={(e) => setIntake((x) => ({ ...x, institution: e.target.value }))}>
                  {institutions.map((i) => (<option key={i} value={i}>{i}</option>))}
                </select>
              </div>

              <div>
                <div className="muted small">Begin term</div>
                <select style={{ width: "100%" }} value={intake.beginTerm} onChange={(e) => setIntake((x) => ({ ...x, beginTerm: e.target.value }))}>
                  {terms.map((t) => (<option key={t} value={t}>{t}</option>))}
                </select>
              </div>

              <div>
                <div className="muted small">Program type</div>
                <select style={{ width: "100%" }} value={intake.programType} onChange={(e) => setIntake((x) => ({ ...x, programType: e.target.value }))}>
                  {programTypes.map((p) => (<option key={p} value={p}>{p}</option>))}
                </select>
              </div>

              <div>
                <div className="muted small">Program name</div>
                <input value={intake.programName} onChange={(e) => setIntake((x) => ({ ...x, programName: e.target.value }))} placeholder="e.g., Computer Network Engr BAS" />
              </div>

              <div>
                <div className="muted small">Plan / Major (if applicable)</div>
                <input value={intake.planOrMajor} onChange={(e) => setIntake((x) => ({ ...x, planOrMajor: e.target.value }))} placeholder="e.g., CNT" />
              </div>
            </div>
          </Card>
        )}

        {tab === "imports" && (
          <Card style={{ height: "calc(100vh - 32px)", overflow: "auto" }}>
            <div style={{ fontSize: 16, fontWeight: 800 }}>Imports (PDF / JSON)</div>
            <div className="muted small" style={{ marginTop: 6 }}>PDFs for audit; JSON exports parsed for credits/rules.</div>

            <div className="hr" style={{ margin: "12px 0" }} />

            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 12 }}>
              <div>
                <div className="muted small">Transcript PDF (upload)</div>
                <input type="file" accept=".pdf" onChange={(e) => {
                  const f = e.target.files?.[0]; if (!f) return;
                  setImportSummary((x: any) => ({ ...(x || {}), transcript_pdf: { name: f.name, size: f.size } }));
                }} />
              </div>

              <div>
                <div className="muted small">Degree audit PDF (upload)</div>
                <input type="file" accept=".pdf" onChange={(e) => {
                  const f = e.target.files?.[0]; if (!f) return;
                  setImportSummary((x: any) => ({ ...(x || {}), degree_audit_pdf: { name: f.name, size: f.size } }));
                }} />
              </div>

              <div>
                <div className="muted small">Course history export JSON (upload)</div>
                <input type="file" accept=".json" onChange={async (e) => {
                  const f = e.target.files?.[0]; if (!f) return;
                  try {
                    const obj = await loadJsonFile(f);
                    setImportSummary((x: any) => ({ ...(x || {}), course_history_json: { name: f.name, size: f.size, rows_count: obj?.rows_count ?? (obj?.rows?.length ?? null) }}));
                    const t = transferablesFromExport(obj);
                    setTransferables(t);
                  } catch (err: any) {
                    setImportSummary((x: any) => ({ ...(x || {}), course_history_json_error: String(err) }));
                  }
                }} />
              </div>

              <div>
                <div className="muted small">Transfer credit export JSON (upload)</div>
                <input type="file" accept=".json" onChange={async (e) => {
                  const f = e.target.files?.[0]; if (!f) return;
                  try {
                    const obj = await loadJsonFile(f);
                    setImportSummary((x: any) => ({ ...(x || {}), transfer_credit_json: { name: f.name, size: f.size, rows_count: obj?.rows_count ?? (obj?.rows?.length ?? null) }}));
                    const t = transferablesFromExport(obj);
                    setTransferables((prev) => {
                      const merged = [...prev, ...t];
                      const m = new Map<string, Transferable>();
                      for (const x of merged) m.set(`${x.course}|${x.credits}`, x);
                      return [...m.values()];
                    });
                  } catch (err: any) {
                    setImportSummary((x: any) => ({ ...(x || {}), transfer_credit_json_error: String(err) }));
                  }
                }} />
              </div>
            </div>

            <div className="hr" style={{ margin: "12px 0" }} />

            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 12 }}>
              <Card style={{ background: "rgba(255,255,255,0.03)" }}>
                <div style={{ fontWeight: 800 }}>Import Summary</div>
                <pre style={{ margin: 0, marginTop: 8, whiteSpace: "pre-wrap", fontSize: 12, lineHeight: 1.35 }}>
                  {JSON.stringify(importSummary, null, 2) || ""}
                </pre>
              </Card>

              <Card style={{ background: "rgba(255,255,255,0.03)" }}>
                <div style={{ fontWeight: 800 }}>Derived Transferables</div>
                <div className="muted small" style={{ marginTop: 6 }}>
                  Count: {transferables.length} | Total credits: {sumCredits(transferables)}
                </div>
                <pre style={{ margin: 0, marginTop: 8, whiteSpace: "pre-wrap", fontSize: 12, lineHeight: 1.35, maxHeight: 260, overflow: "auto" }}>
                  {JSON.stringify(transferables.slice(0, 40), null, 2)}
                </pre>
              </Card>
            </div>
          </Card>
        )}

        {tab === "offerings" && (
          <Card style={{ height: "calc(100vh - 32px)", display: "flex", flexDirection: "column", gap: 12 }}>
            <div style={{ display: "flex", alignItems: "baseline", justifyContent: "space-between" }}>
              <div style={{ fontSize: 16, fontWeight: 800 }}>Offerings Search</div>
              <div className="muted small">Tries <span className="code">/offerings</span> then falls back to <span className="code">/courses</span></div>
            </div>

            <div style={{ display: "flex", gap: 10, alignItems: "center" }}>
              <input style={{ flex: 1 }} value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search: ACCT&201, Zoom, instructor code, etc." onKeyDown={(e) => e.key === "Enter" && searchOfferings()} />
              <button className="btn btnPrimary" onClick={searchOfferings} disabled={loadingOfferings}>{loadingOfferings ? "Searching..." : "Search"}</button>
            </div>

            <div style={{ display: "flex", gap: 10 }}>
              <input placeholder="Filter term (e.g., FALL 2020)" value={filters.term} onChange={(e) => setFilters((x) => ({ ...x, term: e.target.value }))} />
              <input placeholder="Delivery (ONLINE/ZOOM…)" value={filters.delivery} onChange={(e) => setFilters((x) => ({ ...x, delivery: e.target.value }))} />
              <input placeholder="Status (Open/Full…)" value={filters.status} onChange={(e) => setFilters((x) => ({ ...x, status: e.target.value }))} />
              <input placeholder="Instructor" value={filters.instructor} onChange={(e) => setFilters((x) => ({ ...x, instructor: e.target.value }))} />
            </div>

            {err ? <div className="muted">Error: {err}</div> : null}

            <div style={{ display: "flex", gap: 12, flex: 1, minHeight: 0 }}>
              <div className="card" style={{ flex: 1, padding: 12, overflow: "auto" }}>
                <div className="muted small" style={{ marginBottom: 8 }}>Results: {offerings.length}</div>
                {offerings.map((o, i) => (
                  <div key={i} className="card" style={{ padding: 12, marginBottom: 10, cursor: "pointer", background: "rgba(255,255,255,0.03)" }} onClick={() => setSelected(o)}>
                    <div style={{ fontWeight: 800 }}>
                      <span className="code">{o.course_code ?? o.course ?? "—"}</span> <span className="muted">{o.credits ? `(${o.credits} cr)` : ""}</span>
                      <span className="muted small" style={{ marginLeft: 10 }}>{o.term ?? ""}</span>
                    </div>
                    <div className="muted" style={{ marginTop: 4 }}>{o.title ?? ""}</div>
                    <div className="muted small" style={{ marginTop: 6 }}>
                      {o.delivery ? `Delivery: ${o.delivery} | ` : ""}{o.status ? `Status: ${o.status} | ` : ""}{o.instructor ? `Instructor: ${o.instructor}` : ""}
                    </div>
                  </div>
                ))}
              </div>

              <div className="card" style={{ width: 520, padding: 12, overflow: "auto" }}>
                <div style={{ fontWeight: 800 }}>Selected</div>
                {!selected ? <div className="muted" style={{ marginTop: 8 }}>Click a result to set context for Chat/Rules.</div> :
                  <pre style={{ margin: 0, marginTop: 8, whiteSpace: "pre-wrap", fontSize: 12, lineHeight: 1.35 }}>{JSON.stringify(selected, null, 2)}</pre>}
              </div>
            </div>
          </Card>
        )}

        {tab === "rules" && (
          <Card style={{ height: "calc(100vh - 32px)", overflow: "auto" }}>
            <div style={{ fontSize: 16, fontWeight: 800 }}>Rules / Tests</div>
            <div className="muted small" style={{ marginTop: 6 }}>Upload program rules JSON, compare against derived transferables from Imports.</div>
            <div className="hr" style={{ margin: "12px 0" }} />

            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 12 }}>
              <div>
                <div className="muted small">Program rules JSON (upload)</div>
                <input type="file" accept=".json" onChange={async (e) => {
                  const f = e.target.files?.[0]; if (!f) return;
                  try {
                    const obj = await loadJsonFile(f);
                    setRulesDoc(obj as ProgramRulesDoc);
                    setRulesResult(null);
                  } catch (err: any) {
                    setRulesDoc(null);
                    setRulesResult({ error: String(err) });
                  }
                }} />
                <div className="muted small" style={{ marginTop: 8 }}>
                  Transferables: <span className="code">{transferables.length}</span> | Total: <span className="code">{sumCredits(transferables)}</span>
                </div>
                <button className="btn btnPrimary" style={{ marginTop: 10 }} onClick={runRules} disabled={!rulesDoc}>Run evaluation</button>
              </div>

              <div className="card" style={{ padding: 12, background: "rgba(255,255,255,0.03)" }}>
                <div style={{ fontWeight: 800 }}>Rules Doc</div>
                <pre style={{ margin: 0, marginTop: 8, whiteSpace: "pre-wrap", fontSize: 12, lineHeight: 1.35 }}>
                  {rulesDoc ? JSON.stringify(rulesDoc, null, 2) : "(no rules loaded)"}
                </pre>
              </div>
            </div>

            <div className="hr" style={{ margin: "12px 0" }} />

            <div className="card" style={{ padding: 12, background: "rgba(255,255,255,0.03)" }}>
              <div style={{ fontWeight: 800 }}>Evaluation Result</div>
              <pre style={{ margin: 0, marginTop: 8, whiteSpace: "pre-wrap", fontSize: 12, lineHeight: 1.35 }}>
                {rulesResult ? JSON.stringify(rulesResult, null, 2) : "(run evaluation)"}
              </pre>
            </div>

            <div className="muted small" style={{ marginTop: 10 }}>
              Rule types: <span className="code">min_total_credits</span>, <span className="code">requires_course</span>, <span className="code">any_of</span>, <span className="code">min_credits_in_prefixes</span>.
            </div>
          </Card>
        )}

        {tab === "chat" && (
          <div className="card" style={{ padding: 16, display: "flex", flexDirection: "column", gap: 12, height: "calc(100vh - 32px)" }}>
            <div style={{ display: "flex", alignItems: "baseline", justifyContent: "space-between" }}>
              <div style={{ fontSize: 16, fontWeight: 800 }}>Advisor Chat</div>
              <div className="muted small">Uses <span className="code">POST /chat</span> → Ollama</div>
            </div>

            <div style={{ display: "flex", gap: 10, alignItems: "center" }}>
              <input style={{ width: 240 }} value={model} onChange={(e) => setModel(e.target.value)} placeholder="Model (e.g., llama3.1:8b)" />
              <label className="muted small" style={{ display: "flex", gap: 8, alignItems: "center" }}>
                <input type="checkbox" checked={includeSelected} onChange={(e) => setIncludeSelected(e.target.checked)} />
                Include selected offering context
              </label>
            </div>

            <div className="card" style={{ flex: 1, padding: 12, overflow: "auto", background: "rgba(255,255,255,0.03)" }}>
              {msgs.map((m, i) => (
                <div key={i} style={{ marginBottom: 10, display: "flex", justifyContent: m.role === "user" ? "flex-end" : "flex-start" }}>
                  <div className="card" style={{
                    maxWidth: "85%", padding: "10px 12px", borderRadius: 16,
                    background: m.role === "user" ? "rgba(96,165,250,0.18)" : "rgba(255,255,255,0.04)",
                    border: "1px solid rgba(255,255,255,0.10)",
                    fontSize: 14, lineHeight: 1.4, whiteSpace: "pre-wrap"
                  }}>
                    {m.content}
                  </div>
                </div>
              ))}
              <div ref={chatEndRef} />
            </div>

            <div style={{ display: "flex", gap: 10 }}>
              <input style={{ flex: 1 }} value={input} onChange={(e) => setInput(e.target.value)} placeholder="Ask about schedules, credits, rules…" onKeyDown={(e) => e.key === "Enter" && !sending && sendChat()} />
              <button className="btn btnPrimary" onClick={sendChat} disabled={sending}>{sending ? "Sending..." : "Send"}</button>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
'@
Write-Utf8 $AppTsx $NewAppTsx
Write-Host "Wrote: $AppTsx"

# Ensure main.tsx imports index.css
$Main = Get-Content $MainTsx -Raw
if ($Main -notmatch 'import\s+["'']\.\/index\.css["''];') {
  # Insert after first import line
  $Main = $Main -replace '(?m)^(import .*?;\s*)', '$1' + "`nimport `"./index.css`";`n"
  Write-Utf8 $MainTsx $Main
  Write-Host "Patched: $MainTsx (added import ./index.css)"
} else {
  Write-Host "OK: $MainTsx already imports ./index.css"
}

# ----------------------------
#  D) Patch api\app.py (add model support + /offerings if needed)
# ----------------------------
$ApiApp = Join-Path $Root "api\app.py"
if (!(Test-Path $ApiApp)) { throw "Missing $ApiApp" }

Backup-File $ApiApp
$Py = Get-Content $ApiApp -Raw

# Ensure sqlite3 import
if ($Py -notmatch '(?m)^\s*import\s+sqlite3\s*$') {
  if ($Py -match '(?m)^\s*import\s+json\s*$') {
    $Py = $Py -replace '(?m)^\s*import\s+json\s*$', "import json`nimport sqlite3"
  } else {
    $Py = "import sqlite3`n" + $Py
  }
}

# Ensure DB_PATH
if ($Py -notmatch '(?m)^\s*DB_PATH\s*=') {
  if ($Py -match '(?m)^\s*SCHEDULES_JSON\s*=.*$') {
    $Py = $Py -replace '(?m)^(?<line>\s*SCHEDULES_JSON\s*=.*)$', '${line}' + "`nDB_PATH = PROJECT_ROOT / `"data`" / `"baseline`" / `"schedule_offerings.sqlite`""
  } else {
    $Py = "DB_PATH = PROJECT_ROOT / `"data`" / `"baseline`" / `"schedule_offerings.sqlite`"`n" + $Py
  }
}

# Add /offerings endpoint if missing
if ($Py -notmatch '(?m)@app\.get\(\"/offerings\"\)') {
  $OfferingsBlock = @'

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

'@

  if ($Py -match '(?m)^\s*class\s+ChatIn\b') {
    $Py = $Py -replace '(?m)^\s*class\s+ChatIn\b', ($OfferingsBlock + "class ChatIn")
  } else {
    $Py = $Py + "`n" + $OfferingsBlock
  }
}

# Patch ChatIn to accept model
if ($Py -match '(?ms)class\s+ChatIn\(BaseModel\):\s*\n\s*message:\s*str\s*\n') {
  $Py = $Py -replace '(?ms)class\s+ChatIn\(BaseModel\):\s*\n\s*message:\s*str\s*\n', "class ChatIn(BaseModel):`n    message: str`n    model: str | None = None`n"
}

# Patch /chat to use provided model if present
# Insert model assignment after prompt=...
if ($Py -match '(?m)^\s*prompt\s*=\s*body\.message\.strip\(\)\s*$' -and $Py -notmatch '(?m)^\s*model\s*=\s*body\.model') {
  $Py = $Py -replace '(?m)^\s*prompt\s*=\s*body\.message\.strip\(\)\s*$', '    prompt = body.message.strip()' + "`n" + '    model = (body.model or OLLAMA_MODEL)'
}

# Replace json payload model key if still OLLAMA_MODEL
$Py = $Py -replace 'json=\{"model":\s*OLLAMA_MODEL,\s*"prompt":\s*prompt,\s*"stream":\s*False\}', 'json={"model": model, "prompt": prompt, "stream": False}'

Write-Utf8 $ApiApp $Py
Write-Host "Patched: $ApiApp"

# ----------------------------
#  E) Optional: build a ZIP of patched files
# ----------------------------
$ts2 = Get-Date -Format "yyyyMMdd_HHmmss"
$ZipPath = Join-Path $Root "patches\advisor_patch_$ts2.zip"
$ZipItems = @(
  (Join-Path $Root "advisor-ui\src\App.tsx"),
  (Join-Path $Root "advisor-ui\src\index.css"),
  (Join-Path $Root "advisor-ui\src\main.tsx"),
  (Join-Path $Root "api\app.py"),
  (Join-Path $Root "tools\build_schedule_offerings_sqlite.py")
)
Compress-Archive -Path $ZipItems -DestinationPath $ZipPath -Force
Write-Host "Wrote ZIP: $ZipPath"

Write-Host "`nDONE. Next steps:"
Write-Host "1) Build SQLite:   & .\venv\Scripts\python.exe .\tools\build_schedule_offerings_sqlite.py"
Write-Host "2) Run API:        & .\venv\Scripts\python.exe -m uvicorn api.app:app --reload --port 8000"
Write-Host "3) Run GUI:        cd advisor-ui; npm run dev"
