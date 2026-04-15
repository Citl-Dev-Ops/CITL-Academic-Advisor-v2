param([switch]$Force)

$ErrorActionPreference = "Stop"

function Get-RepoRoot {
  # scripts\*.ps1 -> repo root
  return (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
}

function Stamp { Get-Date -Format "yyyyMMdd_HHmmss" }

function Backup-File([string]$Path) {
  if (Test-Path $Path) {
    $bak = "$Path.bak_$(Stamp)"
    Copy-Item $Path $bak -Force
    Write-Host "Backup created: $bak"
  }
}

$ROOT = Get-RepoRoot
Write-Host "Repo root: $ROOT"

# Ensure folders exist
New-Item -ItemType Directory -Force -Path (Join-Path $ROOT "scripts") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $ROOT "api") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $ROOT "snapshots\imports") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $ROOT "advisor-ui\src") | Out-Null

# ---------------------------------------------------------------------
# 1) PATCH api/app.py (fix PROJECT_ROOT + app ordering, add stable routes)
# ---------------------------------------------------------------------
$apiAppPath = Join-Path $ROOT "api\app.py"
Backup-File $apiAppPath

$ApiApp = @'
from __future__ import annotations

import json
import os
import re
import sqlite3
from pathlib import Path
from typing import Any, Dict, List, Optional

import requests
from fastapi import FastAPI, File, HTTPException, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

# -----------------------------
# Paths MUST be defined first
# -----------------------------
PROJECT_ROOT = Path(__file__).resolve().parents[1]
DATA_DIR = PROJECT_ROOT / "data"
BASELINE_DIR = DATA_DIR / "baseline"
SCHEDULES_JSON = BASELINE_DIR / "schedules_2020_2021.json"
DB_PATH = BASELINE_DIR / "schedule_offerings.sqlite"
IMPORTS_DIR = PROJECT_ROOT / "snapshots" / "imports"
IMPORTS_DIR.mkdir(parents=True, exist_ok=True)

# -----------------------------
# App MUST be defined before decorators
# -----------------------------
app = FastAPI(title="CITL Academic Advisor API", version="1.0.0")

# CORS for Vite dev server(s)
ALLOW_ORIGINS = [
    "http://localhost:5173",
    "http://127.0.0.1:5173",
    "http://localhost:5174",
    "http://127.0.0.1:5174",
    "http://localhost:5175",
    "http://127.0.0.1:5175",
]
app.add_middleware(
    CORSMiddleware,
    allow_origins=ALLOW_ORIGINS,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# -----------------------------
# Baseline cache
# -----------------------------
_BASELINE_CACHE: Dict[str, Any] = {}
_COURSE_INDEX: List[Dict[str, Any]] = []


def _load_baseline() -> None:
    global _BASELINE_CACHE, _COURSE_INDEX
    if not SCHEDULES_JSON.exists():
        _BASELINE_CACHE = {}
        _COURSE_INDEX = []
        return

    with SCHEDULES_JSON.open("r", encoding="utf-8") as f:
        _BASELINE_CACHE = json.load(f)

    out: List[Dict[str, Any]] = []
    for sch in _BASELINE_CACHE.get("schedules", []):
        term = sch.get("term") or sch.get("name") or "unknown"
        src = sch.get("source_pdf")
        for e in sch.get("entries", []):
            out.append(
                {
                    "term": term,
                    "course": e.get("course"),
                    "title": e.get("title"),
                    "credits": e.get("credits"),
                    "raw_context": e.get("raw_context", []),
                    "source_pdf": e.get("source_pdf") or src,
                }
            )
    _COURSE_INDEX = out


_load_baseline()


@app.get("/health")
def health() -> Dict[str, Any]:
    return {
        "ok": True,
        "project_root": str(PROJECT_ROOT),
        "baseline_json_exists": SCHEDULES_JSON.exists(),
        "baseline_entries_indexed": len(_COURSE_INDEX),
        "sqlite_exists": DB_PATH.exists(),
    }


@app.get("/baseline/list")
def baseline_list() -> Dict[str, Any]:
    files = []
    if BASELINE_DIR.exists():
        files = [p.name for p in BASELINE_DIR.glob("*.json")]
    return {"count": len(files), "files": sorted(files)}


@app.get("/baseline/{name}")
def baseline_get(name: str) -> Any:
    p = BASELINE_DIR / name
    if not p.exists():
        raise HTTPException(404, f"Not Found: baseline/{name}")
    return json.loads(p.read_text(encoding="utf-8"))


@app.get("/courses")
def courses(q: str = "", limit: int = 50) -> Dict[str, Any]:
    qn = (q or "").strip().lower()
    if not qn:
        return {"query": q, "count": 0, "results": []}

    def hit(row: Dict[str, Any]) -> bool:
        course = (row.get("course") or "").lower()
        title = (row.get("title") or "").lower()
        ctx = " ".join(row.get("raw_context") or []).lower()
        return qn in course or qn in title or qn in ctx

    matches = [r for r in _COURSE_INDEX if hit(r)]
    return {"query": q, "count": min(len(matches), limit), "results": matches[:limit]}


@app.get("/offerings")
def offerings(q: str = "", limit: int = 50) -> Dict[str, Any]:
    if not DB_PATH.exists():
        raise HTTPException(404, "schedule_offerings.sqlite not found; build it first.")

    qn = (q or "").strip()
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


# -----------------------------
# Transcript PDF parsing (student-friendly)
# -----------------------------
class TranscriptParseResult(BaseModel):
    ok: bool
    message: str
    courses: List[Dict[str, Any]]


def _extract_text_pypdf(pdf_path: Path) -> str:
    try:
        from pypdf import PdfReader
    except Exception as e:
        raise HTTPException(500, f"Missing dependency pypdf. Install: pip install pypdf. ({e})")

    reader = PdfReader(str(pdf_path))
    texts: List[str] = []
    for page in reader.pages:
        t = page.extract_text() or ""
        if t.strip():
            texts.append(t)
    return "\n".join(texts)


@app.post("/imports/transcript", response_model=TranscriptParseResult)
async def imports_transcript(file: UploadFile = File(...)) -> TranscriptParseResult:
    if not file.filename.lower().endswith(".pdf"):
        raise HTTPException(400, "Please upload a PDF.")

    safe_name = re.sub(r"[^A-Za-z0-9._-]+", "_", file.filename)
    out_path = IMPORTS_DIR / f"transcript_{safe_name}"
    with out_path.open("wb") as f:
        f.write(await file.read())

    text = _extract_text_pypdf(out_path)
    if not text.strip():
        return TranscriptParseResult(
            ok=True,
            message="PDF has no extractable text (likely image-only). OCR is required to derive courses.",
            courses=[],
        )

    # Heuristic course code extraction: e.g., ENGL& 101, ACCT&201, MATH 800
    course_pat = re.compile(r"\b([A-Z]{2,6}\s*&?\s*\d{3}[A-Z]?)\b")
    found = []
    seen = set()

    for m in course_pat.finditer(text):
        code = re.sub(r"\s+", "", m.group(1)).replace("&", "&").upper()
        if code not in seen:
            seen.add(code)
            found.append({"course_code": code, "credits": None})

    return TranscriptParseResult(
        ok=True,
        message=f"Extracted {len(found)} course code(s) from transcript text.",
        courses=found,
    )


# -----------------------------
# Ollama chat proxy
# -----------------------------
class ChatRequest(BaseModel):
    prompt: str
    model: Optional[str] = None


class ChatReply(BaseModel):
    ok: bool
    reply: str
    error: Optional[str] = None
    model: Optional[str] = None


OLLAMA_HOST = os.environ.get("OLLAMA_HOST", "http://127.0.0.1:11434")
OLLAMA_MODEL_DEFAULT = os.environ.get("OLLAMA_MODEL", "qwen2.5:7b-instruct")


@app.get("/ollama/health")
def ollama_health() -> Dict[str, Any]:
    try:
        r = requests.get(f"{OLLAMA_HOST}/api/tags", timeout=5)
        r.raise_for_status()
        return {"ok": True, "host": OLLAMA_HOST, "tags": r.json()}
    except Exception as e:
        return {"ok": False, "host": OLLAMA_HOST, "error": str(e)}


@app.post("/chat", response_model=ChatReply)
def chat(req: ChatRequest) -> ChatReply:
    prompt = (req.prompt or "").strip()
    if not prompt:
        raise HTTPException(400, "Prompt is required.")

    model = (req.model or "").strip() or OLLAMA_MODEL_DEFAULT

    try:
        r = requests.post(
            f"{OLLAMA_HOST}/api/generate",
            json={"model": model, "prompt": prompt, "stream": False},
            timeout=120,
        )
        r.raise_for_status()
        data = r.json()
        return ChatReply(ok=True, reply=data.get("response", ""), model=model)
    except requests.RequestException as e:
        return ChatReply(ok=False, reply="", error=f"Ollama call failed: {e}", model=model)
'@

Set-Content -LiteralPath $apiAppPath -Encoding UTF8 -Value $ApiApp
Write-Host "Patched: $apiAppPath"

# ---------------------------------------------------------------------
# 2) Ensure requirements include pypdf (needed for transcript parsing)
# ---------------------------------------------------------------------
$reqPath = Join-Path $ROOT "requirements.txt"
if (Test-Path $reqPath) {
  $req = Get-Content $reqPath -Raw
  if ($req -notmatch "(?m)^\s*pypdf\s*$") {
    Backup-File $reqPath
    Add-Content -LiteralPath $reqPath -Encoding UTF8 -Value "`r`npypdf"
    Write-Host "Updated requirements.txt: added pypdf"
  } else {
    Write-Host "requirements.txt already includes pypdf"
  }
} else {
  Write-Host "requirements.txt not found; skipping pypdf injection"
}

# ---------------------------------------------------------------------
# 3) Patch advisor-ui App.tsx (brand + focus bug + student-friendly imports)
# ---------------------------------------------------------------------
$uiAppTsx = Join-Path $ROOT "advisor-ui\src\App.tsx"
Backup-File $uiAppTsx

$UiTsx = @'
import React, { useEffect, useMemo, useRef, useState } from "react";
import "./App.css";

type Page = "intake" | "imports" | "offerings" | "rules" | "chat";

const API_BASE = (import.meta as any).env?.VITE_API_BASE || "http://127.0.0.1:8000";

/**
 * Focus-loss bug fix notes:
 * - Do NOT use user-typed text as part of a React `key`.
 * - Do NOT define component types inside render if they contain inputs.
 * Both cause remounts and loss of focus after each keystroke.
 */

function Sidebar({
  page,
  setPage,
  baselineLabel,
}: {
  page: Page;
  setPage: (p: Page) => void;
  baselineLabel: string;
}) {
  const nav = [
    { id: "intake", label: "Student Intake" },
    { id: "imports", label: "Imports" },
    { id: "offerings", label: "Offerings Search" },
    { id: "rules", label: "Rules / Tests" },
    { id: "chat", label: "Advisor Chat (Ollama)" },
  ] as const;

  return (
    <aside className="sidebar">
      <div className="brand">
        <div className="brandTitle">CITL Academic Advisor</div>
        <div className="brandSub">{baselineLabel}</div>
      </div>

      <div className="nav">
        {nav.map((n) => (
          <button
            key={n.id} // stable key ONLY
            className={"navBtn " + (page === (n.id as Page) ? "active" : "")}
            onClick={() => setPage(n.id as Page)}
          >
            {n.label}
          </button>
        ))}
      </div>

      <div className="footer">
        <div className="muted">API: {API_BASE}</div>
      </div>
    </aside>
  );
}

function Field({
  label,
  value,
  onChange,
  placeholder,
}: {
  label: string;
  value: string;
  onChange: (v: string) => void;
  placeholder?: string;
}) {
  return (
    <label className="field">
      <div className="fieldLabel">{label}</div>
      <input
        className="input"
        value={value}
        placeholder={placeholder}
        onChange={(e) => onChange(e.target.value)}
        // IMPORTANT: no `key` prop, no remount
      />
    </label>
  );
}

function Select({
  label,
  value,
  onChange,
  options,
}: {
  label: string;
  value: string;
  onChange: (v: string) => void;
  options: string[];
}) {
  return (
    <label className="field">
      <div className="fieldLabel">{label}</div>
      <select className="input" value={value} onChange={(e) => onChange(e.target.value)}>
        {options.map((o) => (
          <option key={o} value={o}>
            {o}
          </option>
        ))}
      </select>
    </label>
  );
}

function StudentIntake({
  studentLabel,
  setStudentLabel,
  career,
  setCareer,
  institution,
  setInstitution,
  beginTerm,
  setBeginTerm,
  programType,
  setProgramType,
  programName,
  setProgramName,
  planMajor,
  setPlanMajor,
}: any) {
  return (
    <div className="panel">
      <h2>Student Intake</h2>
      <p className="muted">Define context first. Then upload transcript PDF in Imports.</p>

      <div className="grid2">
        <Field
          label="Student label (optional)"
          value={studentLabel}
          onChange={setStudentLabel}
          placeholder="Test Student"
        />
        <Select
          label="Academic career"
          value={career}
          onChange={setCareer}
          options={["Undergraduate", "Baccalaureate", "Continuing Education"]}
        />

        <Select
          label="Institution"
          value={institution}
          onChange={setInstitution}
          options={["Renton Technical College", "Other"]}
        />
        <Select
          label="Begin term"
          value={beginTerm}
          onChange={setBeginTerm}
          options={["SPRING 2026", "SUMMER 2026", "FALL 2026", "WINTER 2027"]}
        />

        <Select
          label="Program type"
          value={programType}
          onChange={setProgramType}
          options={["Professional Technical", "Academic"]}
        />
        <Field
          label="Program name"
          value={programName}
          onChange={setProgramName}
          placeholder="e.g., Computer Network Engineering"
        />

        <Field
          label="Plan / Major (if applicable)"
          value={planMajor}
          onChange={setPlanMajor}
          placeholder="e.g., CNT"
        />
      </div>

      <div className="muted" style={{ marginTop: 10 }}>
        Next: go to <b>Imports</b> to upload transcript PDF and derive transferables.
      </div>
    </div>
  );
}

function Imports({
  transcriptStatus,
  setTranscriptStatus,
  transferables,
  setTransferables,
}: any) {
  const fileRef = useRef<HTMLInputElement | null>(null);

  async function uploadTranscript(file: File) {
    setTranscriptStatus("Uploading transcript PDF...");
    setTransferables([]);

    const form = new FormData();
    form.append("file", file);

    try {
      const r = await fetch(`${API_BASE}/imports/transcript`, { method: "POST", body: form });
      const data = await r.json();
      if (!r.ok || !data?.ok) {
        setTranscriptStatus(`Transcript parse failed: ${data?.detail || data?.error || r.statusText}`);
        return;
      }
      setTransferables(data.courses || []);
      setTranscriptStatus(data.message || "Transcript parsed.");
    } catch (e: any) {
      setTranscriptStatus(`Network error uploading transcript: ${String(e)}`);
    }
  }

  return (
    <div className="panel">
      <h2>Imports</h2>
      <p className="muted">
        Student-facing: upload a single <b>Transcript PDF</b>. The system derives course codes as transferables.
      </p>

      <div className="grid2">
        <div className="card">
          <div className="cardTitle">Transcript PDF (upload)</div>
          <input
            ref={fileRef}
            type="file"
            accept="application/pdf"
            onChange={(e) => {
              const f = e.target.files?.[0];
              if (f) uploadTranscript(f);
              if (fileRef.current) fileRef.current.value = "";
            }}
          />
          <div className="muted" style={{ marginTop: 8 }}>
            We do not display your raw filename in the UI.
          </div>
        </div>

        <div className="card">
          <div className="cardTitle">Import Status</div>
          <pre className="pre">{transcriptStatus || "No transcript uploaded yet."}</pre>
        </div>
      </div>

      <div className="grid2" style={{ marginTop: 12 }}>
        <div className="card">
          <div className="cardTitle">Derived Transferables</div>
          <div className="muted">Count: {transferables.length}</div>
          <pre className="pre">{JSON.stringify(transferables, null, 2)}</pre>
        </div>

        <div className="card">
          <div className="cardTitle">If transferables are empty…</div>
          <ul className="muted">
            <li>The PDF may be image-only → needs OCR before parsing.</li>
            <li>Try exporting a text-based transcript or degree progress PDF.</li>
          </ul>
        </div>
      </div>
    </div>
  );
}

function OfferingsSearch() {
  return (
    <div className="panel">
      <h2>Offerings Search</h2>
      <p className="muted">Uses /offerings (SQLite) if schedule_offerings.sqlite exists.</p>
      <p className="muted">If missing, build the SQLite index first (baseline tooling).</p>
    </div>
  );
}

function RulesTests() {
  return (
    <div className="panel">
      <h2>Rules / Tests</h2>
      <p className="muted">This is where JSON-based program requirement tests will run (in progress).</p>
    </div>
  );
}

function AdvisorChat({
  model,
  setModel,
  messages,
  setMessages,
  prompt,
  setPrompt,
}: any) {
  const [sending, setSending] = useState(false);
  const abortRef = useRef<AbortController | null>(null);

  const models = useMemo(
    () => [
      "qwen2.5:7b-instruct",
      "llama3.1:8b",
      "llama3.2:3b",
      "phi3:mini",
    ],
    []
  );

  async function send() {
    const p = (prompt || "").trim();
    if (!p || sending) return;

    setSending(true);
    setMessages((m: any[]) => [...m, { role: "user", text: p }]);
    setPrompt("");

    const ac = new AbortController();
    abortRef.current = ac;

    // Hard timeout so UI doesn't hang for 12 minutes
    const t = window.setTimeout(() => ac.abort(), 120000);

    try {
      const r = await fetch(`${API_BASE}/chat`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        signal: ac.signal,
        body: JSON.stringify({ prompt: p, model }),
      });
      const data = await r.json();
      if (!r.ok || !data?.ok) {
        setMessages((m: any[]) => [
          ...m,
          { role: "assistant", text: `Chat failed: ${data?.error || data?.detail || r.statusText}` },
        ]);
      } else {
        setMessages((m: any[]) => [...m, { role: "assistant", text: data.reply || "" }]);
      }
    } catch (e: any) {
      setMessages((m: any[]) => [...m, { role: "assistant", text: `Chat network/timeout error: ${String(e)}` }]);
    } finally {
      window.clearTimeout(t);
      setSending(false);
    }
  }

  return (
    <div className="panel">
      <div className="row">
        <h2 style={{ margin: 0 }}>Advisor Chat</h2>
        <div className="muted">Uses POST /chat → Ollama</div>
      </div>

      <div className="grid2" style={{ marginTop: 10 }}>
        <Select label="Model" value={model} onChange={setModel} options={models} />
        <div className="card">
          <div className="cardTitle">8GB VRAM default</div>
          <div className="muted">
            qwen2.5:7b-instruct is the default target for 8GB GPUs. Larger models may stall.
          </div>
        </div>
      </div>

      <div className="chatBox">
        {messages.length === 0 ? (
          <div className="muted">Ask questions about schedules, credits, and requirements.</div>
        ) : (
          messages.map((m: any, i: number) => (
            <div key={i} className={"msg " + m.role}>
              <div className="msgRole">{m.role}</div>
              <div className="msgText">{m.text}</div>
            </div>
          ))
        )}
      </div>

      <div className="row" style={{ marginTop: 10 }}>
        <input
          className="input"
          value={prompt}
          placeholder="Ask about schedules, credits, rules..."
          onChange={(e) => setPrompt(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Enter") send();
          }}
        />
        <button className="btn" onClick={send} disabled={sending}>
          {sending ? "Sending..." : "Send"}
        </button>
      </div>

      <div className="muted" style={{ marginTop: 8 }}>
        If chat errors, check: API /health and API /ollama/health.
      </div>
    </div>
  );
}

export default function App() {
  const [page, setPage] = useState<Page>("intake");

  const [baselineLabel, setBaselineLabel] = useState("Baseline: schedules_2020_2021.json");

  // Student state
  const [studentLabel, setStudentLabel] = useState("");
  const [career, setCareer] = useState("Undergraduate");
  const [institution, setInstitution] = useState("Renton Technical College");
  const [beginTerm, setBeginTerm] = useState("SPRING 2026");
  const [programType, setProgramType] = useState("Professional Technical");
  const [programName, setProgramName] = useState("");
  const [planMajor, setPlanMajor] = useState("");

  // Imports
  const [transcriptStatus, setTranscriptStatus] = useState("");
  const [transferables, setTransferables] = useState<any[]>([]);

  // Chat
  const [model, setModel] = useState("qwen2.5:7b-instruct");
  const [messages, setMessages] = useState<any[]>([]);
  const [prompt, setPrompt] = useState("");

  useEffect(() => {
    // Verify API is reachable and baseline exists
    fetch(`${API_BASE}/health`)
      .then((r) => r.json())
      .then((d) => {
        if (d?.ok) setBaselineLabel(`Baseline ready (indexed: ${d.baseline_entries_indexed})`);
      })
      .catch(() => setBaselineLabel("Baseline status unknown (API not reachable)"));
  }, []);

  return (
    <div className="app">
      <Sidebar page={page} setPage={setPage} baselineLabel={baselineLabel} />

      <main className="main">
        {page === "intake" && (
          <StudentIntake
            studentLabel={studentLabel}
            setStudentLabel={setStudentLabel}
            career={career}
            setCareer={setCareer}
            institution={institution}
            setInstitution={setInstitution}
            beginTerm={beginTerm}
            setBeginTerm={setBeginTerm}
            programType={programType}
            setProgramType={setProgramType}
            programName={programName}
            setProgramName={setProgramName}
            planMajor={planMajor}
            setPlanMajor={setPlanMajor}
          />
        )}

        {page === "imports" && (
          <Imports
            transcriptStatus={transcriptStatus}
            setTranscriptStatus={setTranscriptStatus}
            transferables={transferables}
            setTransferables={setTransferables}
          />
        )}

        {page === "offerings" && <OfferingsSearch />}
        {page === "rules" && <RulesTests />}

        {page === "chat" && (
          <AdvisorChat
            model={model}
            setModel={setModel}
            messages={messages}
            setMessages={setMessages}
            prompt={prompt}
            setPrompt={setPrompt}
          />
        )}
      </main>
    </div>
  );
}
'@

Set-Content -LiteralPath $uiAppTsx -Encoding UTF8 -Value $UiTsx
Write-Host "Patched: $uiAppTsx"

# ---------------------------------------------------------------------
# 4) Patch advisor-ui/src/App.css (stable dark UI)
# ---------------------------------------------------------------------
$uiCss = Join-Path $ROOT "advisor-ui\src\App.css"
Backup-File $uiCss

$Css = @'
:root {
  color-scheme: dark;
  --bg: #0b1220;
  --panel: #0f1930;
  --panel2: #0c162a;
  --stroke: rgba(255,255,255,0.10);
  --text: rgba(255,255,255,0.92);
  --muted: rgba(255,255,255,0.65);
  --btn: rgba(60,130,255,0.20);
  --btn2: rgba(60,130,255,0.30);
}

* { box-sizing: border-box; }
html, body, #root { height: 100%; }
body {
  margin: 0;
  font-family: system-ui, -apple-system, Segoe UI, Roboto, Arial, sans-serif;
  background: var(--bg);
  color: var(--text);
}

.app {
  height: 100%;
  display: grid;
  grid-template-columns: 280px 1fr;
}

.sidebar {
  padding: 18px;
  border-right: 1px solid var(--stroke);
  background: linear-gradient(180deg, rgba(255,255,255,0.03), transparent);
  display: flex;
  flex-direction: column;
}

.brandTitle { font-size: 18px; font-weight: 700; letter-spacing: 0.2px; }
.brandSub { margin-top: 6px; font-size: 12px; color: var(--muted); }

.nav { margin-top: 16px; display: grid; gap: 10px; }
.navBtn {
  padding: 14px 14px;
  border-radius: 14px;
  border: 1px solid var(--stroke);
  background: rgba(255,255,255,0.03);
  color: var(--text);
  cursor: pointer;
  text-align: center;
}
.navBtn:hover { background: rgba(255,255,255,0.06); }
.navBtn.active { background: var(--btn); border-color: rgba(80,160,255,0.45); }

.footer { margin-top: auto; padding-top: 14px; }
.muted { color: var(--muted); font-size: 13px; }

.main {
  padding: 18px;
  overflow: auto;
}

.panel {
  background: rgba(255,255,255,0.02);
  border: 1px solid var(--stroke);
  border-radius: 18px;
  padding: 18px;
}

.grid2 {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 12px;
}

@media (max-width: 980px) {
  .app { grid-template-columns: 1fr; }
  .grid2 { grid-template-columns: 1fr; }
  .sidebar { border-right: none; border-bottom: 1px solid var(--stroke); }
}

.field { display: grid; gap: 6px; }
.fieldLabel { font-size: 12px; color: var(--muted); }

.input {
  width: 100%;
  padding: 12px 12px;
  border-radius: 14px;
  border: 1px solid var(--stroke);
  background: rgba(0,0,0,0.25);
  color: var(--text);
  outline: none;
}
.input:focus { border-color: rgba(80,160,255,0.55); box-shadow: 0 0 0 3px rgba(80,160,255,0.10); }

.card {
  border: 1px solid var(--stroke);
  border-radius: 16px;
  padding: 14px;
  background: rgba(0,0,0,0.18);
}
.cardTitle { font-weight: 650; margin-bottom: 8px; }

.pre {
  margin: 0;
  padding: 12px;
  border-radius: 12px;
  background: rgba(0,0,0,0.25);
  border: 1px solid rgba(255,255,255,0.08);
  overflow: auto;
  max-height: 320px;
  font-size: 12px;
}

.row { display: flex; gap: 10px; align-items: center; }

.btn {
  padding: 12px 14px;
  border-radius: 14px;
  border: 1px solid rgba(80,160,255,0.45);
  background: var(--btn);
  color: var(--text);
  cursor: pointer;
}
.btn:hover { background: var(--btn2); }
.btn:disabled { opacity: 0.65; cursor: not-allowed; }

.chatBox {
  margin-top: 12px;
  border: 1px solid var(--stroke);
  border-radius: 16px;
  background: rgba(0,0,0,0.18);
  padding: 12px;
  min-height: 360px;
  max-height: 520px;
  overflow: auto;
}

.msg {
  border: 1px solid rgba(255,255,255,0.08);
  border-radius: 14px;
  padding: 10px;
  margin-bottom: 10px;
  background: rgba(255,255,255,0.03);
}
.msg.user { background: rgba(80,160,255,0.10); }
.msgRole { font-size: 11px; color: var(--muted); margin-bottom: 6px; }
.msgText { white-space: pre-wrap; }
'@

Set-Content -LiteralPath $uiCss -Encoding UTF8 -Value $Css
Write-Host "Patched: $uiCss"

# ---------------------------------------------------------------------
# 5) Add Install + Run scripts for cohort reproducibility
# ---------------------------------------------------------------------
$installPath = Join-Path $ROOT "scripts\Install-CITLAdvisor.ps1"
Backup-File $installPath

$Install = @'
param([switch]$SkipOllama)

$ErrorActionPreference = "Stop"
$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

function Need($cmd, $hint) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    Write-Host ""
    Write-Host "MISSING: $cmd"
    Write-Host "Fix: $hint"
    exit 1
  }
}

Need python "Install Python 3.11+ and ensure it's on PATH"
Need npm "Install Node.js LTS (includes npm) and ensure it's on PATH"

Write-Host "Repo: $ROOT"

# Python venv
if (-not (Test-Path (Join-Path $ROOT "venv\Scripts\Activate.ps1"))) {
  Write-Host "Creating venv..."
  python -m venv (Join-Path $ROOT "venv")
}

Write-Host "Activating venv..."
& (Join-Path $ROOT "venv\Scripts\Activate.ps1")

Write-Host "Installing Python requirements..."
python -m pip install --upgrade pip
python -m pip install -r (Join-Path $ROOT "requirements.txt")

# UI deps
Push-Location (Join-Path $ROOT "advisor-ui")
if (-not (Test-Path ".\node_modules")) {
  Write-Host "Installing UI npm packages..."
  npm install
} else {
  Write-Host "UI node_modules already present."
}
Pop-Location

if (-not $SkipOllama) {
  if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) {
    Write-Host ""
    Write-Host "NOTE: Ollama not found (chat will not work)."
    Write-Host "Install via: winget install -e --id Ollama.Ollama"
  }
}

Write-Host ""
Write-Host "DONE. Next run:"
Write-Host "  powershell -ExecutionPolicy Bypass -File .\scripts\Run-CITLAdvisor.ps1"
'@

Set-Content -LiteralPath $installPath -Encoding UTF8 -Value $Install
Write-Host "Wrote: $installPath"

$runPath = Join-Path $ROOT "scripts\Run-CITLAdvisor.ps1"
Backup-File $runPath

$Run = @'
$ErrorActionPreference = "Stop"
$ROOT = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

# Activate venv
& (Join-Path $ROOT "venv\Scripts\Activate.ps1") | Out-Null

Write-Host "Starting API on :8000 ..."
Start-Process powershell -ArgumentList @(
  "-NoExit",
  "-Command",
  "cd `"$ROOT`"; & `"$ROOT\venv\Scripts\python.exe`" -m uvicorn api.app:app --reload --port 8000"
) | Out-Null

Write-Host "Starting UI on :5173 ..."
Start-Process powershell -ArgumentList @(
  "-NoExit",
  "-Command",
  "cd `"$ROOT\advisor-ui`"; npm run dev -- --port 5173"
) | Out-Null

Start-Sleep -Seconds 2
Write-Host "Opening UI FIRST: http://localhost:5173"
Start-Process "http://localhost:5173" | Out-Null

Write-Host ""
Write-Host "API health:    http://127.0.0.1:8000/health"
Write-Host "Ollama health: http://127.0.0.1:8000/ollama/health"
'@

Set-Content -LiteralPath $runPath -Encoding UTF8 -Value $Run
Write-Host "Wrote: $runPath"

Write-Host ""
Write-Host "PATCH COMPLETE."
Write-Host "Now run:"
Write-Host "  powershell -ExecutionPolicy Bypass -File .\scripts\Install-CITLAdvisor.ps1"
Write-Host "  powershell -ExecutionPolicy Bypass -File .\scripts\Run-CITLAdvisor.ps1"
