#!/bin/bash
# Tests for r_repos.R (mirror guarantee + runtime.txt snapshots) and for how
# renv.sh reads runtime.txt. Needs Rscript; uses a local fake package mirror,
# no network. Run: bash execution/tests/test_r_repos.sh
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../src"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <got> <want>
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2', want '$3'"; fails=$((fails+1)); fi
}

# --- fake mirror: <base>/<date>/src/contrib/PACKAGES and a linux-binary variant ---
mk_index() { mkdir -p "$1/src/contrib"; printf 'Package: foo\nVersion: 1.0\n\n' > "$1/src/contrib/PACKAGES"; }
mk_index "$T/mirror/2022-01-01"
mk_index "$T/mirror/__linux__/noble/2023-03-03"
mk_index "$T/mirror/2023-03-03"
BASE="file://$T/mirror"
cran_after() {  # cran_after [VAR=val ...] -> prints repos["CRAN"] chosen by r_repos.R
    env "$@" R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e \
      'source(Sys.getenv("R_REPOS_SETUP_FILE")); cat(unname(getOption("repos")["CRAN"]))' 2>/dev/null
}

check "no snapshot -> default mirror"        "$(cran_after R_X=1)" "https://cloud.r-project.org"
check "snapshot found"                        "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2022-01-01)" "$BASE/2022-01-01"
check "linux binary url preferred"            "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2023-03-03 R_SNAPSHOT_CODENAME=noble)" "$BASE/__linux__/noble/2023-03-03"
check "codename without binaries -> plain"    "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2022-01-01 R_SNAPSHOT_CODENAME=noble)" "$BASE/2022-01-01"
check "missing snapshot -> default mirror"    "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=1999-01-01)" "https://cloud.r-project.org"
msg=$(env R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=1999-01-01 R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'source(Sys.getenv("R_REPOS_SETUP_FILE"))' 2>&1)
check "missing snapshot says so"              "$(echo "$msg" | grep -c 'is not available')" "1"
# a repos list with Bioconductor but no CRAN entry keeps Bioconductor
got=$(env R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'options(repos = c(BioCsoft = "https://bioc.example")); source(Sys.getenv("R_REPOS_SETUP_FILE")); r <- getOption("repos"); cat(names(r), sep = ",")' 2>/dev/null)
check "keeps other repos when CRAN missing"   "$got" "BioCsoft,CRAN"
got=$(env R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'options(repos = c(CRAN = "https://my.mirror")); source(Sys.getenv("R_REPOS_SETUP_FILE")); cat(unname(getOption("repos")["CRAN"]))' 2>/dev/null)
check "keeps a user-chosen CRAN"              "$got" "https://my.mirror"

# --- renv.sh: runtime.txt handling (sourcing renv.sh needs log() and a few vars) ---
detect() {  # detect <repo-layout-spec...>  -> prints "date|log-lines-matching"
    local d="$T/repo_$RANDOM"; mkdir -p "$d"
    for kv in "$@"; do mkdir -p "$d/$(dirname "${kv%%=*}")"; printf '%b' "${kv#*=}" > "$d/${kv%%=*}"; done
    ( log() { echo "$*"; }; LOG_FILE=/dev/null; REPO_NAME=t; R_LIB_BASE_DIR="$T/libs"
      source "$SRC/renv.sh"; unset R_USE_SNAPSHOT_X
      detect_r_version "$d" > "$d/out.txt"        # direct call: exports must survive (as in setup_r_env)
      echo "date=${R_SNAPSHOT_DATE:-none}"; cat "$d/out.txt" )
}
out=$(detect "runtime.txt=r-4.1-2022-01-01\n");            check "runtime.txt sets snapshot date"   "$(echo "$out" | grep -c '^date=2022-01-01')" "1"
out=$(detect ".binder/runtime.txt=r-2019-05-01\n");         check ".binder/runtime.txt (old format)" "$(echo "$out" | grep -c '^date=2019-05-01')" "1"
out=$(detect "runtime.txt=r-4.1-2022-01-01\n" 'renv.lock={"R":{"Version":"4.1.0"},"Packages":{}}'); check "renv.lock wins over snapshot" "$(echo "$out" | grep -c '^date=none')" "1"
out=$(detect "README.md=x\n");                              check "no runtime.txt -> no snapshot"    "$(echo "$out" | grep -c '^date=none')" "1"
out=$(R_USE_SNAPSHOT=0 detect "runtime.txt=r-4.1-2022-01-01\n"); check "R_USE_SNAPSHOT=0 disables"   "$(echo "$out" | grep -c '^date=none')" "1"
out=$(detect "runtime.txt=r-4.1-2022-01-01\n");            check "version mismatch is warned"       "$(echo "$out" | grep -c 'WARNING: repo asks for R 4.1')" "1"

[ "$fails" -eq 0 ] && echo "ALL PASSED" || { echo "$fails FAILED"; exit 1; }
