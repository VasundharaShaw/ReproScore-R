#!/bin/bash
# Flow test for .Rmd/.qmd notebooks: discovery, conversion, double execution,
# comparison, DB rows. Uses the python3 kernel as a stand-in for IRkernel, with
# chunk code that is valid in both languages, so it needs no R packages.
# Needs: jupyter, nbconvert, nbdime, jupytext, sqlite3, git.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$HERE/.." && pwd)"
for c in jupyter jupytext sqlite3 git; do command -v $c >/dev/null || { echo "SKIP: $c not installed"; exit 0; }; done
T=$(mktemp -d); [ -n "$KEEP" ] || trap 'rm -rf "$T"' EXIT; echo "# tmp: $T"
fails=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2', want '$3'"; fails=$((fails+1)); fi; }

# ---- fixture repository ----
R="$T/fixture"; mkdir -p "$R/sub" "$R/renv/library"; cd "$R"; git init -q
cat > a.Rmd <<'X'
---
title: "A"
---
Some text.

```{r setup}
x = 2
```

```{r}
print(x * 3)
```
X
cat > sub/b.qmd <<'X'
---
title: "B"
---
```{r}
#| echo: false
y = 5
print(y + 1)
```
X
cat > f.Rmd <<'X'
```{r}
stop("boom")
```
X
printf '```{python}\nprint(1)\n```\n' > py_only.Rmd
printf 'no code here\n' > plain.qmd
cp a.Rmd renv/library/vendored.Rmd
python3 - <<'PY'
import nbformat as nbf
def nb(lang, name, path):
    n = nbf.v4.new_notebook(); n.cells = [nbf.v4.new_code_cell("x = 1")]
    n.metadata["kernelspec"] = {"name": name, "language": lang, "display_name": name}
    nbf.write(n, path)
nb("R", "ir", "e.ipynb"); nb("python", "python3", "d.ipynb")
PY
git add -A; git -c user.email=t@t -c user.name=t commit -qm init

# ---- discovery ----
found=$(python3 "$PROJECT_ROOT/src/find_r_notebooks.py" "$R")
check "discovery finds R notebooks only" "$found" "a.Rmd;e.ipynb;f.Rmd;sub/b.qmd"

# ---- pipeline flow ----
export PROJECT_ROOT
source "$PROJECT_ROOT/config/config.sh"
export DB_FILE="$T/test.sqlite"; OUTPUT_DB_FILE="$DB_FILE"
OUTPUT_DIR="$T/out"; LOG_DIR="$T/out/logs"; REPOS_DIR="$T/out/repos"
for f in logging checks db renv notebooks repo; do source "$PROJECT_ROOT/src/$f.sh"; done
export PYTHONPATH="$PROJECT_ROOT:$PYTHONPATH"
mkdir -p "$LOG_DIR" "$REPOS_DIR"
check_r_harness() { return 0; }
setup_r_env() { return 0; }
cleanup_r_env() { return 0; }
R_KERNEL_NAME=python3
ensure_pipeline_tables 2>/dev/null
REPO_ID=$(get_or_create_repo_id "file://$R"); export REPO_ID
process_repo "file://$R" "" "" "" > "$T/run.log" 2>&1

q() { sqlite3 "$DB_FILE" "$1"; }
check "run status"                       "$(q "SELECT run_status FROM repository_runs ORDER BY id DESC LIMIT 1;")" "SUCCESS"
check "notebooks registered"             "$(q "SELECT group_concat(name,';') FROM (SELECT name FROM notebooks ORDER BY name);")" "a.Rmd;e.ipynb;f.Rmd;sub/b.qmd"
check "a.Rmd executed OK"                "$(q "SELECT execution_status FROM notebook_executions WHERE notebook_name='a.Rmd';")" "SUCCESS"
check "b.qmd executed OK"                "$(q "SELECT execution_status FROM notebook_executions WHERE notebook_name='sub/b.qmd';")" "SUCCESS"
check "f.Rmd error is recorded"          "$(q "SELECT execution_status FROM notebook_executions WHERE notebook_name='f.Rmd';")" "SUCCESS_WITH_ERRORS"
check "a.Rmd: 2 code cells"              "$(q "SELECT total_code_cells FROM notebook_executions WHERE notebook_name='a.Rmd';")" "2"
check "a.Rmd deterministic (run1==run2)" "$(q "SELECT identical_cells_count||'/'||different_cells_count FROM notebook_reproducibility_metrics WHERE notebook_id=(SELECT id FROM notebooks WHERE name='a.Rmd');")" "2/0"
check "a.Rmd score is 1.0"               "$(q "SELECT reproducibility_score FROM notebook_reproducibility_metrics WHERE notebook_id=(SELECT id FROM notebooks WHERE name='a.Rmd');")" "1.0"
check "plain ipynb path still works"     "$(q "SELECT execution_status FROM notebook_executions WHERE notebook_name='e.ipynb';")" "SUCCESS"
D="$REPOS_DIR/fixture"
check "generated notebooks exist"        "$(ls "$D/a.Rmd_src.ipynb" "$D/a.Rmd_first.ipynb" "$D/a.Rmd_output.ipynb" 2>/dev/null | wc -l | tr -d ' ')" "3"
check "converted notebook has R kernel"  "$(python3 -c "import json;print(json.load(open('$D/a.Rmd_src.ipynb'))['metadata']['kernelspec']['name'])")" "python3"
# generated files must never be picked up as notebooks
check "generated files not rediscovered" "$(python3 "$PROJECT_ROOT/src/find_r_notebooks.py" "$D")" "a.Rmd;e.ipynb;f.Rmd;sub/b.qmd"

[ "$fails" -eq 0 ] && echo "ALL PASSED" || { echo "$fails FAILED"; tail -40 "$T/run.log"; exit 1; }
