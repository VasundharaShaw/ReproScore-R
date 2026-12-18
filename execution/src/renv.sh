#!/bin/bash

# =============================================================================
# renv.sh — R environment setup + notebook execution (replaces pyenv.sh)
#
# Design: "inject the harness, not the science".
#   * The HARNESS (R, Rscript, jupyter/nbconvert, IRkernel with kernel "ir",
#     renv, remotes, rmarkdown, knitr) is provided by the host — the GitHub
#     Actions workflow, or the JupyterHub image in the sandbox. This script
#     only CHECKS for it; it never installs R itself.
#   * The repo's own SCIENCE dependencies are restored from, in priority order:
#       1. renv.lock           -> renv::restore()
#       2. DESCRIPTION and/or install.R (Binder style: DESCRIPTION deps first,
#                                 then install.R)  -> remotes::install_deps(), Rscript install.R
#       3. none of these       -> scan the notebooks for library()/require()/pkg::
#                                 and install each package one by one (non-fatal)
#     Each file is looked up in the repo root, then .binder/, then binder/.
#     runtime.txt (r-<version>-<YYYY>-<MM>-<DD>) is read for the log (R version,
#     package snapshot date).
#
# Scope (v1): R-kernel .ipynb notebooks only. .Rmd / .qmd / .R are not handled
# here yet.
#
# Contract (same as pyenv.sh, so repo.sh / main.sh need only rename calls):
#   setup_r_env <repo_dir>          sets ENV_ERROR_TYPE / ENV_ERROR_MESSAGE on failure
#   run_in_r_env <repo_dir>         reads NOTEBOOK_PATHS, writes $LOG_DIR/notebook_execution_times.log
#   cleanup_r_env
#   analyze_env_error <log_file>
#
# Globals read:  REPO_NAME, NOTEBOOK_PATHS, LOG_FILE, LOG_DIR
# Tunables:      R_LIB_BASE_DIR (default ~/.repo_rlibs)
#                NB_CELL_TIMEOUT (seconds per cell, default 600)
#                NB_TIMEOUT      (seconds per notebook, default 1800)
# =============================================================================

R_LIB_BASE_DIR="${R_LIB_BASE_DIR:-$HOME/.repo_rlibs}"
NB_CELL_TIMEOUT="${NB_CELL_TIMEOUT:-600}"
NB_TIMEOUT="${NB_TIMEOUT:-1800}"
R_KERNEL_NAME="${R_KERNEL_NAME:-ir}"

ENV_ERROR_TYPE=""
ENV_ERROR_MESSAGE=""

# Base/recommended packages that ship with R and must never be installed.
R_BASE_PKGS=" base compiler datasets graphics grDevices grid methods parallel splines stats stats4 tcltk tools utils "


# -----------------------------------------------------------------------------
# check_r_harness()
# Verifies the injected tooling is present. Fails fast with a specific error
# type so a broken runner is not mistaken for a broken repo.
# -----------------------------------------------------------------------------
check_r_harness() {
    local missing=""

    command -v Rscript >/dev/null 2>&1 || missing="$missing Rscript"
    command -v jupyter >/dev/null 2>&1 || missing="$missing jupyter"

    if echo "${NOTEBOOK_PATHS:-}" | grep -qiE '\.(rmd|qmd)(;|$)'; then
        command -v jupytext >/dev/null 2>&1 || missing="$missing jupytext"
    fi

    if [ -z "$missing" ]; then
        local pkg
        for pkg in IRkernel renv remotes rmarkdown knitr; do
            Rscript -e "quit(status = !requireNamespace('$pkg', quietly = TRUE))" \
                >/dev/null 2>&1 || missing="$missing R:$pkg"
        done
        jupyter kernelspec list 2>/dev/null | grep -qw "$R_KERNEL_NAME" \
            || missing="$missing kernel:$R_KERNEL_NAME"
    fi

    if [ -n "$missing" ]; then
        log "[RENV] Harness incomplete, missing:$missing"
        ENV_ERROR_TYPE="HARNESS_MISSING"
        ENV_ERROR_MESSAGE="R harness incomplete, missing:$missing"
        return 1
    fi

    log "[RENV] Harness OK: $(Rscript --version 2>&1 | head -1)"
    return 0
}


# -----------------------------------------------------------------------------
# find_env_file <repo_dir> <name>
# Echoes the first existing <repo_dir>/{,.binder/,binder/}<name> (Binder-style
# repos keep their environment files in .binder/ or binder/).
# -----------------------------------------------------------------------------
find_env_file() {
    local repo_dir="$1" name="$2" d
    for d in "" ".binder/" "binder/"; do
        if [ -f "$repo_dir/${d}${name}" ]; then
            echo "$repo_dir/${d}${name}"
            return 0
        fi
    done
    return 1
}

# Repository setup (CRAN mirror guarantee + optional runtime.txt snapshot) lives
# in r_repos.R and is sourced by every Rscript call that installs packages.
R_REPOS_SETUP_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/r_repos.R"
export R_REPOS_SETUP_FILE


# -----------------------------------------------------------------------------
# detect_r_version()
# Informational only (R itself is injected, not installed here). Reports the
# version the repo asks for, so a mismatch is visible in the log.
#   1. renv.lock   "R": { "Version": "4.3.1" }
#   2. DESCRIPTION Depends: R (>= 4.1.0)
# -----------------------------------------------------------------------------
detect_r_version() {
    local repo_dir="$1" requested=""
    unset R_SNAPSHOT_DATE R_SNAPSHOT_CODENAME

    local lock_file desc_file rt_file
    lock_file=$(find_env_file "$repo_dir" renv.lock) || lock_file=""
    desc_file=$(find_env_file "$repo_dir" DESCRIPTION) || desc_file=""
    rt_file=$(find_env_file "$repo_dir" runtime.txt) || rt_file=""

    if [ -n "$lock_file" ]; then
        requested=$(grep -m1 -A3 '"R"' "$lock_file" \
            | grep -oE '"Version"[[:space:]]*:[[:space:]]*"[0-9.]+"' \
            | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)
        [ -n "$requested" ] && log "[RENV] R version requested by renv.lock: $requested"
    fi
    if [ -z "$requested" ] && [ -n "$desc_file" ]; then
        requested=$(grep -oE 'R[[:space:]]*\(>=?[[:space:]]*[0-9.]+\)' "$desc_file" \
            | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)
        [ -n "$requested" ] && log "[RENV] R version requested by DESCRIPTION: $requested"
    fi
    # Binder runtime.txt: r-<version>-<YYYY>-<MM>-<DD>  or  r-<YYYY>-<MM>-<DD>
    # The date selects a package snapshot (see r_repos.R); renv.lock pins its own
    # versions, so the date is ignored when a lockfile exists.
    if [ -n "$rt_file" ]; then
        local rt snap rt_ver
        rt=$(head -n 1 "$rt_file" | tr -d '[:space:]')
        snap=$(echo "$rt" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -1)
        rt_ver=$(echo "$rt" | sed -nE 's/^r-([0-9]+\.[0-9]+(\.[0-9]+)?)-.*/\1/p')
        if [ -n "$rt_ver" ] || [ -n "$snap" ]; then
            log "[RENV] runtime.txt: R ${rt_ver:-(version not given)}${snap:+, package snapshot date $snap}"
            if [ -z "$requested" ]; then
                requested="${rt_ver:-(snapshot only)}"
            fi
            if [ -n "$snap" ] && [ -z "$lock_file" ] && [ "${R_USE_SNAPSHOT:-1}" = "1" ]; then
                export R_SNAPSHOT_DATE="$snap"
                if [ "$(uname -s)" = "Linux" ] && [ -r /etc/os-release ]; then
                    R_SNAPSHOT_CODENAME=$(. /etc/os-release; echo "${VERSION_CODENAME:-}")
                    export R_SNAPSHOT_CODENAME
                fi
                log "[RENV] Packages will be installed from the $snap snapshot."
            elif [ -n "$snap" ] && [ -n "$lock_file" ]; then
                log "[RENV] renv.lock pins package versions; snapshot date ignored."
            elif [ -n "$snap" ]; then
                log "[RENV] R_USE_SNAPSHOT=0; snapshot date ignored."
            fi
        fi
    fi
    [ -z "$requested" ] && log "[RENV] No R version declared by repo."

    local in_use
    in_use=$(Rscript -e 'cat(as.character(getRversion()))' 2>/dev/null)
    log "[RENV] R version in use: $in_use"
    # Mismatch warning on major.minor (patch differences are not worth reporting).
    if echo "$requested" | grep -qE '^[0-9]+\.[0-9]+'; then
        local want_mm have_mm
        want_mm=$(echo "$requested" | grep -oE '^[0-9]+\.[0-9]+')
        have_mm=$(echo "$in_use" | grep -oE '^[0-9]+\.[0-9]+')
        [ -n "$have_mm" ] && [ "$want_mm" != "$have_mm" ] && \
            log "[RENV] WARNING: repo asks for R $requested but R $in_use is injected."
    fi
}


# -----------------------------------------------------------------------------
# install_packages_from_notebooks()
# Fallback when the repo declares nothing. Extracts library(x), require(x),
# requireNamespace("x") and x:: from the notebooks and installs each package
# from CRAN, then Bioconductor. One by one, failures are non-fatal (mirrors
# the pip loop in pyenv.sh).
# -----------------------------------------------------------------------------
install_packages_from_notebooks() {
    local repo_dir="$1" pkgs="" nb full

    IFS=';' read -ra _NBS <<< "$NOTEBOOK_PATHS"
    for nb in "${_NBS[@]}"; do
        nb=$(echo "$nb" | xargs)
        full="$repo_dir/$nb"
        [ -f "$full" ] || continue
        # ipynb stores code as JSON strings, so quotes appear as \" — tolerate it.
        pkgs="$pkgs
$(grep -ohE '(library|require|requireNamespace|loadNamespace)\([[:space:]]*\\?["'"'"']?[A-Za-z][A-Za-z0-9.]*' "$full" \
    | sed -E 's/.*\([[:space:]]*\\?["'"'"']?//')
$(grep -ohE '[A-Za-z][A-Za-z0-9.]*::' "$full" | sed 's/:://')"
    done

    pkgs=$(echo "$pkgs" | grep -E '^[A-Za-z][A-Za-z0-9.]+$' | sort -u)

    local final="" p
    for p in $pkgs; do
        case "$R_BASE_PKGS" in *" $p "*) continue ;; esac
        final="$final $p"
    done
    final=$(echo "$final" | xargs)

    if [ -z "$final" ]; then
        log "[RENV] No package references found in notebooks."
        return 0
    fi
    log "[RENV] Packages referenced by notebooks: $final"

    for p in $final; do
        log "[RENV] Installing: $p"
        if (cd "$repo_dir" && Rscript -e "
            source(Sys.getenv('R_REPOS_SETUP_FILE'))
            p <- '$p'
            if (!requireNamespace(p, quietly = TRUE))
              install.packages(p, quiet = TRUE)
            if (!requireNamespace(p, quietly = TRUE) &&
                requireNamespace('BiocManager', quietly = TRUE))
              BiocManager::install(p, ask = FALSE, update = FALSE, quiet = TRUE)
            quit(status = !requireNamespace(p, quietly = TRUE))
        " >> "$LOG_FILE" 2>&1); then
            log "[RENV] ✓ $p"
        else
            log "[RENV] ✗ $p (skipping, non-fatal)"
        fi
    done
    return 0
}


# -----------------------------------------------------------------------------
# install_binder_style() <repo_dir> <desc_file> <install_r>
# Binder semantics: DESCRIPTION deps first, then install.R. Sets ENV_ERROR_*.
# Binder's base image ships devtools, so it is installed here when install.R
# uses it (harness-side, like remotes).
# -----------------------------------------------------------------------------
install_binder_style() {
    local repo_dir="$1" desc_file="$2" install_r="$3"
    if [ -n "$desc_file" ]; then
        log "[RENV] DESCRIPTION found (${desc_file#$repo_dir/}) — running remotes::install_deps()"
        if ! (cd "$repo_dir" && Rscript -e \
            "source(Sys.getenv('R_REPOS_SETUP_FILE')); remotes::install_deps(dirname(commandArgs(TRUE)[1]), dependencies = TRUE, upgrade = 'never')" \
            "$desc_file") >> "$LOG_FILE" 2>&1; then
            log "[ERROR] [RENV] install_deps() failed"
            ENV_ERROR_TYPE="DESCRIPTION_INSTALL_FAIL"
            ENV_ERROR_MESSAGE="remotes::install_deps() failed (see log)"
            return 1
        fi
    fi
    if [ -n "$install_r" ]; then
        log "[RENV] install.R found (${install_r#$repo_dir/}) — running it"
        if grep -q 'devtools' "$install_r"; then
            log "[RENV] install.R uses devtools — installing it first (Binder's base image provides it)."
            (cd "$repo_dir" && Rscript -e \
                "source(Sys.getenv('R_REPOS_SETUP_FILE')); if (!requireNamespace('devtools', quietly = TRUE)) install.packages('devtools')") >> "$LOG_FILE" 2>&1 \
                || log "[WARN] [RENV] could not install devtools"
        fi
        if ! (cd "$repo_dir" && Rscript -e \
            "source(Sys.getenv('R_REPOS_SETUP_FILE')); source(commandArgs(TRUE)[1], echo = TRUE)" "$install_r") >> "$LOG_FILE" 2>&1; then
            log "[ERROR] [RENV] install.R failed"
            ENV_ERROR_TYPE="INSTALL_SCRIPT_FAIL"
            ENV_ERROR_MESSAGE="install.R failed (see log)"
            return 1
        fi
    fi
    return 0
}


# -----------------------------------------------------------------------------
# setup_r_env()
# Prepares an isolated R library for the repo and restores its dependencies.
# The library lives OUTSIDE the repo (RENV_PATHS_LIBRARY / R_LIBS_USER) so the
# clone stays clean.
#
# Sets globals: REPO_R_LIB_DIR
# -----------------------------------------------------------------------------
setup_r_env() {
    local repo_dir="$1"

    ENV_ERROR_TYPE=""
    ENV_ERROR_MESSAGE=""

    # --- 1. Harness ---
    check_r_harness || return 1
    detect_r_version "$repo_dir"

    # --- 2. Fresh per-repo library, outside the clone ---
    mkdir -p "$R_LIB_BASE_DIR"
    REPO_R_LIB_DIR="$R_LIB_BASE_DIR/$REPO_NAME"
    if [ -d "$REPO_R_LIB_DIR" ]; then
        log "[RENV] Removing existing library at $REPO_R_LIB_DIR"
        rm -rf "$REPO_R_LIB_DIR"
    fi
    mkdir -p "$REPO_R_LIB_DIR"
    export REPO_R_LIB_DIR
    export RENV_PATHS_LIBRARY="$REPO_R_LIB_DIR"   # renv root (it adds platform subfolders below this)
    # The harness (IRkernel, renv, remotes, ...) may live in a user library
    # (e.g. on CI runners where the system library is not writable). Remember
    # where R finds it BEFORE we override R_LIBS_USER, and keep it on the path
    # behind the repo's own library. Captured once so batch mode stays stable.
    if [ -z "${HARNESS_R_LIBS:-}" ]; then
        HARNESS_R_LIBS=$(Rscript -e 'cat(.libPaths(), sep = ":")' 2>/dev/null | tail -n 1)
        export HARNESS_R_LIBS
    fi
    export R_LIBS_USER="$REPO_R_LIB_DIR${HARNESS_R_LIBS:+:$HARNESS_R_LIBS}"   # repo lib first
    export RENV_CONFIG_PAK_ENABLED=FALSE
    log "[RENV] Package library: $REPO_R_LIB_DIR"
    # Show which package repository installs will use (and whether a snapshot was
    # accepted), because that decides binary vs. source installs and run time.
    # Skipped for renv.lock repos: renv restores from the lockfile's own sources.
    if ! find_env_file "$repo_dir" renv.lock >/dev/null; then
        Rscript -e "source(Sys.getenv('R_REPOS_SETUP_FILE')); message('[RENV] Package repository: ', getOption('repos')[['CRAN']])" 2>&1 \
            | grep '^\[RENV\]' | while IFS= read -r line; do log "$line"; done
    fi

    # --- 3. Restore the repo's dependencies ---
    local lock_file desc_file install_r
    lock_file=$(find_env_file "$repo_dir" renv.lock) || lock_file=""
    desc_file=$(find_env_file "$repo_dir" DESCRIPTION) || desc_file=""
    install_r=$(find_env_file "$repo_dir" install.R) || install_r=""

    if [ -n "$lock_file" ]; then
        log "[RENV] renv.lock found (${lock_file#$repo_dir/}) — running renv::restore()"
        if ! (cd "$repo_dir" && Rscript -e \
            "source(Sys.getenv('R_REPOS_SETUP_FILE')); renv::restore(lockfile = commandArgs(TRUE)[1], prompt = FALSE)" "$lock_file") >> "$LOG_FILE" 2>&1; then
            log "[ERROR] [RENV] renv::restore() failed"
            ENV_ERROR_TYPE="RENV_RESTORE_FAIL"
            ENV_ERROR_MESSAGE="renv::restore() failed (see log)"
            return 1
        fi

        # renv adds its own platform/R-version subfolders below RENV_PATHS_LIBRARY
        # (e.g. <lib>/macos/R-4.6/<arch>/), so R_LIBS_USER must point at the
        # directory renv actually used, not at the one we handed it. Ask renv.
        # (tail -n 1: renv may print startup messages before the path.)
        local renv_lib
        renv_lib=$(cd "$repo_dir" && Rscript -e 'cat(renv::paths$library(project = "."))' 2>/dev/null | tail -n 1)
        if [ -z "$renv_lib" ] || [ ! -d "$renv_lib" ]; then
            log "[ERROR] [RENV] Could not locate the renv project library (got: '$renv_lib')"
            ENV_ERROR_TYPE="RENV_RESTORE_FAIL"
            ENV_ERROR_MESSAGE="renv restore finished but its library could not be located"
            return 1
        fi
        # Sanity check: the lockfile lists packages, so the library must not be empty.
        if grep -q '"Package"' "$lock_file" && [ -z "$(ls -A "$renv_lib" 2>/dev/null)" ]; then
            log "[ERROR] [RENV] renv::restore() reported success but the library is empty: $renv_lib"
            ENV_ERROR_TYPE="RENV_RESTORE_FAIL"
            ENV_ERROR_MESSAGE="renv::restore() produced an empty library"
            return 1
        fi
        export R_LIBS_USER="$renv_lib${HARNESS_R_LIBS:+:$HARNESS_R_LIBS}"
        log "[RENV] renv library in use: $renv_lib"
    elif [ -n "$desc_file" ] || [ -n "$install_r" ]; then
        if ! install_binder_style "$repo_dir" "$desc_file" "$install_r"; then
            # An old snapshot often cannot be built by the current R (and Binder
            # would have used the matching old R). Retry once with current CRAN.
            if [ -n "${R_SNAPSHOT_DATE:-}" ]; then
                log "[RENV] Install failed with the $R_SNAPSHOT_DATE snapshot; retrying with current CRAN."
                unset R_SNAPSHOT_DATE R_SNAPSHOT_CODENAME
                rm -rf "${REPO_R_LIB_DIR:?}"/* 2>/dev/null
                install_binder_style "$repo_dir" "$desc_file" "$install_r" || return 1
            else
                return 1
            fi
        fi
    else
        log "[RENV] No renv.lock, DESCRIPTION or install.R — falling back to notebook scan."
        install_packages_from_notebooks "$repo_dir"
    fi

    log "[RENV] Environment ready."
    return 0
}


# -----------------------------------------------------------------------------
# _nbconvert_execute <dir> <input.ipynb> <output.ipynb>   (exit code of nbconvert)
# -----------------------------------------------------------------------------
_nbconvert_execute() {
    local dir="$1" in_nb="$2" out_nb="$3" timeout_cmd=""
    command -v timeout >/dev/null 2>&1 && timeout_cmd="timeout $NB_TIMEOUT"
    (
        cd "$dir"
        $timeout_cmd jupyter nbconvert \
            --to notebook --execute --allow-errors \
            --ExecutePreprocessor.kernel_name="$R_KERNEL_NAME" \
            --ExecutePreprocessor.timeout="$NB_CELL_TIMEOUT" \
            "$in_nb" --output "$out_nb" >> "$LOG_FILE" 2>&1
    )
}

# -----------------------------------------------------------------------------
# _run_source_notebook <full_path> <notebook_path>
# .Rmd/.qmd have no saved outputs to compare against, so they are converted to
# a notebook (jupytext), executed TWICE in the R kernel, and the two runs are
# compared: that measures determinism (same code, same environment, same
# results) instead of agreement with outputs that were never committed.
#   <base>_src.ipynb     converted, not executed
#   <base>_first.ipynb   run 1  -> plays the role of the "original" in the comparison
#   <base>_output.ipynb  run 2  -> the executed notebook
# Sets SRC_NB_DURATION and SRC_NB_STATUS (EXEC_FAIL | SUCCESS | SUCCESS_WITH_ERRORS).
# -----------------------------------------------------------------------------
_run_source_notebook() {
    local full_path="$1" nb_path="$2" dir base t0 t1
    dir=$(dirname "$full_path"); base=$(basename "$nb_path")
    SRC_NB_DURATION=0; SRC_NB_STATUS="EXEC_FAIL"

    # --from Rmd for both: jupytext's own qmd reader needs the quarto CLI, while
    # R chunks (```{r}) and "#| option" lines read fine through the Rmd reader.
    # Reading from stdin also stops jupytext from guessing the format from a
    # ".qmd" extension.
    if ! jupytext --from Rmd --to ipynb --set-kernel "$R_KERNEL_NAME" \
            --output "$dir/${base}_src.ipynb" - < "$full_path" >> "$LOG_FILE" 2>&1 \
        || [ ! -f "$dir/${base}_src.ipynb" ]; then
        log "[RENV] Could not convert $nb_path to a notebook (jupytext)"
        return 1
    fi
    log "[RENV]   run 1/2: $nb_path"
    _nbconvert_execute "$dir" "${base}_src.ipynb" "${base}_first.ipynb" || true
    [ -f "$dir/${base}_first.ipynb" ] || { log "[RENV] Run 1 produced no output for $nb_path"; return 1; }

    log "[RENV]   run 2/2: $nb_path"
    t0=$(date +%s)
    _nbconvert_execute "$dir" "${base}_src.ipynb" "${base}_output.ipynb" || true
    t1=$(date +%s); SRC_NB_DURATION=$(( t1 - t0 ))
    [ -f "$dir/${base}_output.ipynb" ] || { log "[RENV] Run 2 produced no output for $nb_path"; return 1; }

    if grep -q '"output_type": "error"' "$dir/${base}_output.ipynb"; then
        SRC_NB_STATUS="SUCCESS_WITH_ERRORS"
    else
        SRC_NB_STATUS="SUCCESS"
    fi
    return 0
}

# -----------------------------------------------------------------------------
# run_in_r_env()
# Executes each R-kernel notebook in NOTEBOOK_PATHS with nbconvert, using the
# IRkernel. Writes the same status lines to the exec log as pyenv.sh did, so
# notebooks.sh / the comparison step are unaffected:
#   SUCCESS | SUCCESS_WITH_ERRORS | EXEC_FAIL
# --allow-errors keeps going past failing cells; per-cell and per-notebook
# timeouts stop one bad repo from consuming the whole job.
# -----------------------------------------------------------------------------
run_in_r_env() {
    local repo_dir="$1"

    ENV_ERROR_TYPE=""
    ENV_ERROR_MESSAGE=""

    local EXEC_LOG="$LOG_DIR/notebook_execution_times.log"

    if [ -z "$NOTEBOOK_PATHS" ]; then
        log "[RENV] No NOTEBOOK_PATHS provided, nothing to execute."
        ENV_ERROR_TYPE="NO_NOTEBOOK_PATHS"
        ENV_ERROR_MESSAGE="NOTEBOOK_PATHS was empty"
        return 1
    fi

    local timeout_cmd=""
    command -v timeout >/dev/null 2>&1 && timeout_cmd="timeout $NB_TIMEOUT"

    local any_executed=false

    IFS=';' read -ra NOTEBOOKS <<< "$NOTEBOOK_PATHS"
    for NOTEBOOK_PATH in "${NOTEBOOKS[@]}"; do
        NOTEBOOK_PATH=$(echo "$NOTEBOOK_PATH" | xargs)
        local full_path="$repo_dir/$NOTEBOOK_PATH"

        if [ ! -f "$full_path" ]; then
            log "[RENV] Notebook not found: $full_path"
            echo "EXEC_FAIL|$REPO_NAME|$NOTEBOOK_PATH|0|NOTEBOOK_NOT_FOUND" | tee -a "$EXEC_LOG"
            continue
        fi

        case "${NOTEBOOK_PATH,,}" in
            *.rmd|*.qmd)
                log "[RENV] Executing R document (twice, for determinism): $NOTEBOOK_PATH"
                if _run_source_notebook "$full_path" "$NOTEBOOK_PATH"; then
                    any_executed=true
                    log "[RENV] Document executed ($SRC_NB_STATUS): $NOTEBOOK_PATH"
                    echo "$SRC_NB_STATUS|$REPO_NAME|$NOTEBOOK_PATH|$SRC_NB_DURATION" | tee -a "$EXEC_LOG"
                else
                    echo "EXEC_FAIL|$REPO_NAME|$NOTEBOOK_PATH|$SRC_NB_DURATION" | tee -a "$EXEC_LOG"
                fi
                continue ;;
        esac

        local notebook_dir base_name output_nb
        notebook_dir=$(dirname "$full_path")
        base_name=$(basename "$NOTEBOOK_PATH" .ipynb)
        output_nb="$notebook_dir/${base_name}_output.ipynb"

        log "[RENV] Executing notebook: $NOTEBOOK_PATH"
        local start_ts end_ts duration exit_code=0
        start_ts=$(date +%s)

        # Run from the notebook's own directory so relative paths resolve.
        # '|| exit_code=$?' keeps a failing notebook from aborting under set -e.
        (
            cd "$notebook_dir"
            $timeout_cmd jupyter nbconvert \
                --to notebook \
                --execute \
                --allow-errors \
                --ExecutePreprocessor.kernel_name="$R_KERNEL_NAME" \
                --ExecutePreprocessor.timeout="$NB_CELL_TIMEOUT" \
                "$(basename "$NOTEBOOK_PATH")" \
                --output "${base_name}_output.ipynb" \
                >> "$LOG_FILE" 2>&1
        ) || exit_code=$?

        end_ts=$(date +%s)
        duration=$(( end_ts - start_ts ))

        if [ ! -f "$output_nb" ]; then
            log "[RENV] Output notebook not created for $NOTEBOOK_PATH (exit $exit_code)"
            echo "EXEC_FAIL|$REPO_NAME|$NOTEBOOK_PATH|$duration" | tee -a "$EXEC_LOG"
            continue
        fi

        any_executed=true

        if grep -q '"output_type": "error"' "$output_nb"; then
            log "[RENV] Notebook executed with errors: $NOTEBOOK_PATH"
            echo "SUCCESS_WITH_ERRORS|$REPO_NAME|$NOTEBOOK_PATH|$duration" | tee -a "$EXEC_LOG"
        else
            log "[RENV] Notebook executed successfully: $NOTEBOOK_PATH"
            echo "SUCCESS|$REPO_NAME|$NOTEBOOK_PATH|$duration" | tee -a "$EXEC_LOG"
        fi
    done

    if [ "$any_executed" = false ]; then
        ENV_ERROR_TYPE="NOTEBOOK_EXECUTION_ERROR"
        ENV_ERROR_MESSAGE="No notebooks were successfully executed"
        return 1
    fi

    return 0
}


# -----------------------------------------------------------------------------
# cleanup_r_env() — remove the repo's package library.
# -----------------------------------------------------------------------------
cleanup_r_env() {
    unset R_SNAPSHOT_DATE R_SNAPSHOT_CODENAME
    if [ -n "$REPO_R_LIB_DIR" ] && [ -d "$REPO_R_LIB_DIR" ]; then
        log "[RENV] Cleaning up library: $REPO_R_LIB_DIR"
        rm -rf "$REPO_R_LIB_DIR"
    fi
}


# -----------------------------------------------------------------------------
# analyze_env_error() — classify a failed run from the log. Runs after
# run_in_r_env fails. Sets ENV_ERROR_TYPE / ENV_ERROR_MESSAGE.
# Order matters: most specific first.
# -----------------------------------------------------------------------------
analyze_env_error() {
    local log_file="$1"
    local error_type="ENV_RUN_FAIL"
    local error_message="Environment execution failed"

    if grep -qi "NoSuchKernel\|No such kernel" "$log_file"; then
        error_type="KERNEL_NOT_FOUND"
        error_message="Jupyter kernel '$R_KERNEL_NAME' not found"
    elif grep -qiE "there is no package called|package .* required but not available|could not find package" "$log_file"; then
        error_type="PACKAGE_NOT_FOUND"
        local missing
        missing=$(grep -oE "there is no package called [‘'\"]?[A-Za-z0-9.]+" "$log_file" | head -1 \
                  | grep -oE "[A-Za-z0-9.]+$")
        error_message="Missing R package: ${missing:-unknown}"
    elif grep -qiE "package or namespace load failed|loadNamespace|unable to load shared object" "$log_file"; then
        error_type="NAMESPACE_LOAD_ERROR"
        error_message="R package or namespace failed to load"
    elif grep -qiE "installation of package.*had non-zero exit status|compilation failed|configuration failed" "$log_file"; then
        error_type="PACKAGE_INSTALL_ERROR"
        error_message="R package failed to build (likely a missing system library)"
    elif grep -qiE "cannot allocate vector|cannot allocate memory" "$log_file"; then
        error_type="MEMORY_ERROR"
        error_message="Out of memory error"
    elif grep -qiE "TimeoutError|Cell execution timed out|timed out" "$log_file"; then
        error_type="TIMEOUT_ERROR"
        error_message="Execution timed out"
    elif grep -qiE "cannot open (the )?connection|cannot open file|No such file or directory" "$log_file"; then
        error_type="FILE_ERROR"
        error_message="A file the notebook needs could not be opened"
    elif grep -qiE "Could not resolve host|URLError|cannot open URL|download.* failed" "$log_file"; then
        error_type="NETWORK_ERROR"
        error_message="Network connection error"
    elif grep -qi "nbconvert.*failed\|Error executing the notebook\|Error executing notebook" "$log_file"; then
        error_type="NOTEBOOK_EXECUTION_ERROR"
        error_message="Failed to execute notebook"
    fi

    ENV_ERROR_TYPE="$error_type"
    ENV_ERROR_MESSAGE="$error_message"
}