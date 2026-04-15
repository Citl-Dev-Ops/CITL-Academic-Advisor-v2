#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${ROOT}/venv/bin/python"
UI_DIR="${ROOT}/advisor-ui"
UI_DIST_INDEX="${UI_DIR}/dist/index.html"
PORT="${PORT:-8765}"
REBUILD_UI="${REBUILD_UI:-0}"

if [[ ! -x "${PY}" ]]; then
  echo "Python venv missing at ${PY}. Create/install first."
  echo "Example: python3 -m venv venv && ./venv/bin/pip install -r requirements.txt"
  exit 1
fi

if ! command -v npm >/dev/null 2>&1; then
  echo "npm is required. Install Node.js LTS first."
  exit 1
fi

pushd "${UI_DIR}" >/dev/null
if [[ ! -d node_modules ]]; then
  echo "Installing UI dependencies..."
  npm ci
fi
if [[ "${REBUILD_UI}" == "1" || ! -f "${UI_DIST_INDEX}" ]]; then
  echo "Building static GUI bundle (no Vite runtime needed)..."
  npm run build
fi
popd >/dev/null

exec "${PY}" "${ROOT}/desktop/gui_app.py" --port "${PORT}" "$@"
