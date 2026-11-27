#!/bin/bash
###############################################################################
# CPRPMC — Entry Point
#
# Usage: ./run.sh
#
# This script checks dependencies, then launches the pipeline.
###############################################################################

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "============================================"
echo "   CPRPMC Reproducibility Pipeline"
echo "============================================"

fail() { echo "[ERROR] $*"; exit 1; }

command -v python3 >/dev/null 2>&1 || fail "python3 not found. Please install Python 3."
command -v sqlite3 >/dev/null 2>&1 || fail "sqlite3 not found. Please install SQLite."
command -v git     >/dev/null 2>&1 || fail "git not found. Please install git."
command -v Rscript >/dev/null 2>&1 || fail "Rscript not found. Please install R (>= 4.1)."
command -v jupyter >/dev/null 2>&1 || fail "jupyter not found. Run: pip install jupyter nbconvert"

echo "[CHECK] All dependencies found."
echo ""

exec bash "$SCRIPT_DIR/pipeline/main.sh" "$@"
