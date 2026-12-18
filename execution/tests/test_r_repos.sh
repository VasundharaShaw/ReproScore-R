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
mk_index() {  # mk_index <dir> [binary]
    mkdir -p "$1/src/contrib"
    printf 'Package: foo\nVersion: 1.0\n' > "$1/src/contrib/PACKAGES"
    [ "$2" = binary ] && printf 'Built: R 4.4.0; x86_64-pc-linux-gnu; 2024-01-01 00:00:00 UTC; unix\n' >> "$1/src/contrib/PACKAGES"
    printf '\n' >> "$1/src/contrib/PACKAGES"
}
mk_index "$T/mirror/2022-01-01"                          # source-only snapshot
mk_index "$T/mirror/2021-05-05" binary
mk_index "$T/mirror/__linux__/noble/2023-03-03" binary
mk_index "$T/mirror/2023-03-03"
BASE="file://$T/mirror"
cran_after() {  # cran_after [VAR=val ...] -> prints repos["CRAN"] chosen by r_repos.R
    env R_BINARY_LATEST=0 "$@" R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e \
      'source(Sys.getenv("R_REPOS_SETUP_FILE")); cat(unname(getOption("repos")["CRAN"]))' 2>/dev/null
}

check "no snapshot -> default mirror"        "$(cran_after R_X=1)" "https://cloud.r-project.org"
check "binary snapshot found"                 "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2021-05-05)" "$BASE/2021-05-05"
check "source-only snapshot skipped"          "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2022-01-01)" "https://cloud.r-project.org"
check "source-only allowed when opted in"     "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2022-01-01 R_SNAPSHOT_ALLOW_SOURCE=1)" "$BASE/2022-01-01"
msg=$(env R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2022-01-01 R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'source(Sys.getenv("R_REPOS_SETUP_FILE"))' 2>&1)
check "source-only skip says why"             "$(echo "$msg" | grep -c 'no binary packages')" "1"
check "linux binary url preferred"            "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2023-03-03 R_SNAPSHOT_CODENAME=noble)" "$BASE/__linux__/noble/2023-03-03"
check "codename without binaries -> plain"    "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=2021-05-05 R_SNAPSHOT_CODENAME=noble)" "$BASE/2021-05-05"
check "missing snapshot -> default mirror"    "$(cran_after R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=1999-01-01)" "https://cloud.r-project.org"
msg=$(env R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_DATE=1999-01-01 R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'source(Sys.getenv("R_REPOS_SETUP_FILE"))' 2>&1)
check "missing snapshot says so"              "$(echo "$msg" | grep -c 'is not available')" "1"
# a repos list with Bioconductor but no CRAN entry keeps Bioconductor
got=$(env R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'options(repos = c(BioCsoft = "https://bioc.example")); source(Sys.getenv("R_REPOS_SETUP_FILE")); r <- getOption("repos"); cat(names(r), sep = ",")' 2>/dev/null)
check "keeps other repos when CRAN missing"   "$got" "BioCsoft,CRAN"
got=$(env R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'options(repos = c(CRAN = "https://my.mirror")); source(Sys.getenv("R_REPOS_SETUP_FILE")); cat(unname(getOption("repos")["CRAN"]))' 2>/dev/null)
check "keeps a user-chosen CRAN"              "$got" "https://my.mirror"

# --- current Linux binaries are used when no snapshot applies ---
mk_index "$T/mirror/__linux__/noble/latest" binary
lat() { env R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_CODENAME=noble "$@" R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e \
  'source(Sys.getenv("R_REPOS_SETUP_FILE")); cat(unname(getOption("repos")["CRAN"]))' 2>/dev/null; }
check "no snapshot -> latest binaries"        "$(lat R_X=1)" "$BASE/__linux__/noble/latest"
check "source-only snapshot -> latest binaries" "$(lat R_SNAPSHOT_DATE=2022-01-01)" "$BASE/__linux__/noble/latest"
check "R_BINARY_LATEST=0 keeps default"       "$(lat R_BINARY_LATEST=0)" "https://cloud.r-project.org"
got=$(env R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_CODENAME=noble R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'options(repos = c(CRAN = "https://packagemanager.posit.co/cran/__linux__/noble/2024-01-01")); source(Sys.getenv("R_REPOS_SETUP_FILE")); cat(unname(getOption("repos")["CRAN"]))' 2>/dev/null)
check "existing package-manager repo kept"    "$got" "https://packagemanager.posit.co/cran/__linux__/noble/2024-01-01"
got=$(env R_SNAPSHOT_BASE=$BASE R_SNAPSHOT_CODENAME=jammy R_REPOS_SETUP_FILE="$SRC/r_repos.R" Rscript --vanilla -e 'source(Sys.getenv("R_REPOS_SETUP_FILE")); cat(unname(getOption("repos")["CRAN"]))' 2>/dev/null)
check "no binaries for this distro -> default" "$got" "https://cloud.r-project.org"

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

# --- retry with current CRAN when the snapshot install fails; devtools on demand ---
REAL_RSCRIPT=$(command -v Rscript)
mkdir -p "$T/fakebin"
cat > "$T/fakebin/Rscript" <<FEOF
#!/bin/bash
if [[ "\$*" == *"source(commandArgs"* && -n "\${R_SNAPSHOT_DATE:-}" ]]; then echo "simulated snapshot build failure"; exit 1; fi
if [[ "\$*" == *"install.packages('devtools')"* ]]; then echo "DEVTOOLS-INSTALL-REQUESTED"; exit 0; fi
exec "$REAL_RSCRIPT" "\$@"
FEOF
chmod +x "$T/fakebin/Rscript"
retry_case() {  # retry_case <install.R body>
    local d="$T/retry_$RANDOM"; mkdir -p "$d"; echo "r-4.1-2019-02-01" > "$d/runtime.txt"; printf '%s\n' "$1" > "$d/install.R"
    ( log() { echo "$*"; }; LOG_FILE="$d/log.txt"; REPO_NAME=rt; R_LIB_BASE_DIR="$T/libs"
      export PATH="$T/fakebin:$PATH"; source "$SRC/renv.sh"; check_r_harness() { return 0; }
      setup_r_env "$d" > "$d/out.txt" 2>&1; echo "rc=$?" >> "$d/out.txt" )
    cat "$d/out.txt" "$d/log.txt"
}
out=$(retry_case 'cat("hi\n")')
check "snapshot failure -> retried, env ready" "$(echo "$out" | grep -c 'retrying with current CRAN')$(echo "$out" | grep -c '^rc=0')" "11"
out=$(retry_case 'devtools::install_github("x/y")')
check "devtools installed when used"          "$([ "$(echo "$out" | grep -c 'DEVTOOLS-INSTALL-REQUESTED')" -ge 1 ] && echo yes)" "yes"
out=$(retry_case 'cat("no dev tools here\n")')
check "devtools skipped when unused"          "$(echo "$out" | grep -c 'DEVTOOLS-INSTALL-REQUESTED')" "0"

# --- the chosen package repository is written to the log ---
d="$T/replog"; mkdir -p "$d"; echo "r-4.1-2021-05-05" > "$d/runtime.txt"; echo 'cat("x\n")' > "$d/install.R"
out=$( ( log() { echo "$*"; }; LOG_FILE="$d/log.txt"; REPO_NAME=rl; R_LIB_BASE_DIR="$T/libs"; export R_SNAPSHOT_BASE="$BASE"
         source "$SRC/renv.sh"; check_r_harness() { return 0; }; setup_r_env "$d" ) 2>&1 )
check "log shows snapshot repository"         "$(echo "$out" | grep -c "Package repository: $BASE/2021-05-05")" "1"
d="$T/replog2"; mkdir -p "$d"; echo "r-4.1-2022-01-01" > "$d/runtime.txt"; echo 'cat("x\n")' > "$d/install.R"
out=$( ( log() { echo "$*"; }; LOG_FILE="$d/log.txt"; REPO_NAME=rl2; R_LIB_BASE_DIR="$T/libs"; export R_SNAPSHOT_BASE="$BASE"
         source "$SRC/renv.sh"; check_r_harness() { return 0; }; setup_r_env "$d" ) 2>&1 )
check "log explains skipped source snapshot"  "$(echo "$out" | grep -c 'has no binary packages')" "1"

[ "$fails" -eq 0 ] && echo "ALL PASSED" || { echo "$fails FAILED"; exit 1; }
