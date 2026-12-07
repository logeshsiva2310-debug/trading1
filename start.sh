#!/usr/bin/env bash
# StrixCharts launcher for Linux / macOS (the original Start.bat is Windows-only).
# First run creates .venv and installs the pinned requirements; later runs just start the server.
set -euo pipefail
cd "$(dirname "$0")"

PYTHON="${PYTHON:-python3}"
if ! command -v "$PYTHON" >/dev/null 2>&1; then
  echo "Python 3.12+ is required (try: PYTHON=python3.13 ./start.sh)"; exit 1
fi

if [ ! -x .venv/bin/python ]; then
  echo "First start: creating .venv ..."
  "$PYTHON" -m venv .venv
fi

# reinstall only when requirements.txt changed (same trick Start.bat uses)
if ! cmp -s requirements.txt .venv/requirements.installed 2>/dev/null; then
  echo "Installing components ..."
  .venv/bin/python -m pip install --quiet --upgrade pip
  .venv/bin/python -m pip install --quiet -r requirements.txt
  cp requirements.txt .venv/requirements.installed
fi

exec .venv/bin/python -m server "$@"
