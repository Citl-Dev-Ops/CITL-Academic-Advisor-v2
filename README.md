# CITL Academic Advisor v2.0

> **Lead Developer:** Wahaj Al Obid
> **Lead Developer:** Wahaj Al Obid | **Project Lead:** Doc McDowell — CITL AI and Systems Architect

AI-powered degree pathway advisor and course planner for RTC students. Combines a React/TypeScript frontend with a local Python API server and an Ollama LLM backend to deliver personalized academic guidance — fully offline, campus-deployable.

## What It Does

- **Degree Pathway Planner** — maps student transfer credits and remaining requirements toward program completion
- **AI Course Advisor** — local LLM answers questions about course prerequisites, scheduling, and degree options
- **CTCLink Integration** — fetches real RTC course schedule data for accurate planning
- **Desktop App** — packaged as a standalone desktop application via Electron/Tauri wrapper
- **Offline-first** — all AI runs locally via Ollama; no student data leaves the campus network

## Tech Stack

| Layer | Technology |
|-------|-----------|
| Frontend | React 18, TypeScript, Vite |
| API Server | Python (FastAPI / Flask) |
| AI Backend | Ollama (local LLM) |
| Data | RTC CTCLink schedule data, PDF parsing |
| Desktop | Electron / desktop wrapper |

## Skills Trained (IT Workforce Portfolio)

| Skill | Job Board Keyword |
|-------|------------------|
| Full-stack web development | React, TypeScript, REST API |
| Local LLM integration | Ollama, LLM API, AI tools |
| Python API development | FastAPI, Flask, REST |
| Educational data systems | Student information systems, CTCLink |
| Offline AI deployment | Edge AI, on-prem AI, air-gapped |

## Portfolio Output

Working full-stack AI advisor demo, API documentation, and a documented AI integration architecture — portfolio-ready for software developer and AI engineer roles.

## Quick Start

```bash
# Install Python dependencies
pip install -r requirements.txt

# Start the API server
cd api && python app.py

# In a new terminal — start the frontend
cd advisor-ui && npm install && npm run dev
```

Requires [Ollama](https://ollama.ai) running locally with at least one model pulled.

> **Note:** Venv, Ollama, and Node.js are not included in this repo.
> See `scripts/` for bootstrap installers for Windows and Ubuntu.

## Authors & Contributors

| Name | Role |
|------|------|
| **Abdo Mohammed** | Lead Developer — Factbook AI Engine & RAG Systems |
| **Wahaj Al Obid** | Lead Developer — Academic Advisor v2.0 |
| **Doc McDowell** | Project Lead, CITL AI and Systems Architect |
| **Jerome Anti Porta** | Developer — UI/UX, App Integration |
| **Jonathan Reed** | Developer — LLMOps & Model Management |
| **Peter Anderson** | Developer — AV/IT Operations & Network Tools |
| **Will Cram** | Developer — E-Learning Administrator and Software Architect |
| **William Grainger** | Developer — Technical Writing & Documentation Tools |
| **Mason Jones** | Developer — Staff Toolkit & Field Apps |

> Renton Technical College — Center for Instructional Technology & Learning (CITL)
> Department of IT & Cybersecurity Workforce Development
