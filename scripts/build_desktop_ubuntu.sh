#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${ROOT}/venv/bin/python"
UI_DIR="${ROOT}/advisor-ui"

if [[ ! -x "${PY}" ]]; then
  echo "Missing venv python at ${PY}. Install first."
  exit 1
fi

if ! command -v npm >/dev/null 2>&1; then
  echo "npm is required. Install Node.js LTS first."
  exit 1
fi

pushd "${UI_DIR}" >/dev/null
if [[ ! -d node_modules ]]; then
  npm ci
fi
npm run build
popd >/dev/null

"${PY}" -m PyInstaller \
  --noconfirm \
  --windowed \
  --name CITLAcademicAdvisor \
  --add-data "advisor-ui/dist:advisor-ui/dist" \
  --add-data "data:data" \
  --add-data "snapshots:snapshots" \
  desktop/gui_app.py

echo
echo "Ubuntu desktop build ready at: ./dist/CITLAcademicAdvisor/CITLAcademicAdvisor"
