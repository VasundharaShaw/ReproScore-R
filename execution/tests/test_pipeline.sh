#!/bin/bash
# End-to-end smoke test. Needs a real R harness (Rscript, jupyter, IRkernel "ir").
#
# Usage:
#   TEST_REPO=https://github.com/<owner>/<r-repo> \
#   TEST_NOTEBOOKS="path/in/repo/notebook.ipynb" \
#   bash tests/test_pipeline.sh
#
# TEST_NOTEBOOKS may be left empty to auto-discover R notebooks.
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

: "${TEST_REPO:?Set TEST_REPO to a GitHub repo URL that contains R notebooks}"
TEST_NOTEBOOKS="${TEST_NOTEBOOKS:-}"

source "$PROJECT_ROOT/config/config.sh"
export DB_FILE="$PROJECT_ROOT/output/db/test.sqlite"
OUTPUT_DB_FILE="$DB_FILE"
source "$PROJECT_ROOT/src/logging.sh"
source "$PROJECT_ROOT/src/checks.sh"
source "$PROJECT_ROOT/src/db.sh"
source "$PROJECT_ROOT/src/renv.sh"
source "$PROJECT_ROOT/src/notebooks.sh"
source "$PROJECT_ROOT/src/repo.sh"
export PYTHONPATH="$PROJECT_ROOT:$PYTHONPATH"

initialize_directories
ensure_pipeline_tables

REPO_ID=$(get_or_create_repo_id "$TEST_REPO")
export REPO_ID
process_repo "$TEST_REPO" "$TEST_NOTEBOOKS" "" ""

RUN_STATUS=$(sqlite3 "$DB_FILE" "SELECT run_status FROM repository_runs ORDER BY id DESC LIMIT 1;")
echo "[TEST] run_status: $RUN_STATUS"
sqlite3 "$DB_FILE" "SELECT notebook_name, execution_status, error_category FROM notebook_executions;"

if [ "$RUN_STATUS" = "SUCCESS" ]; then
    echo "[TEST] PASSED"
else
    echo "[TEST] FAILED"; exit 1
fi
rm -f "$DB_FILE"
