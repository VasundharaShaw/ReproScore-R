# r_repos.R — package-repository setup for the repo's environment install.
# Sourced by every Rscript call in renv.sh:  source(Sys.getenv("R_REPOS_SETUP_FILE"))
#
#   1. Guarantees a CRAN mirror. Non-interactive R aborts ("trying to use CRAN
#      without setting a mirror") when install.packages() is called without one.
#   2. If R_SNAPSHOT_DATE is set (renv.sh reads it from the repo's runtime.txt),
#      points CRAN at the Posit Package Manager snapshot of that date, so the
#      packages are the versions the authors had. On Linux the binary-serving
#      URL is tried first (R_SNAPSHOT_CODENAME, e.g. "noble"); if a snapshot
#      cannot be reached the default CRAN is kept and a message says so.
#
# Environment (all optional):
#   R_SNAPSHOT_DATE      YYYY-MM-DD
#   R_SNAPSHOT_CODENAME  Linux distro codename for binary packages
#   R_SNAPSHOT_BASE      mirror root (default https://packagemanager.posit.co/cran)
#   R_SNAPSHOT_ALLOW_SOURCE  1 = also accept snapshots that only offer source packages
#   R_BINARY_LATEST      0 = do not switch to the package manager's current Linux binaries
local({
  repos <- getOption("repos")
  cran <- if (is.null(repos)) NA_character_ else unname(repos["CRAN"])
  if (is.na(cran) || identical(cran, "@CRAN@"))
    repos <- c(repos[setdiff(names(repos), "CRAN")], CRAN = "https://cloud.r-project.org")

  base <- sub("/+$", "", Sys.getenv("R_SNAPSHOT_BASE", "https://packagemanager.posit.co/cran"))
  codename <- Sys.getenv("R_SNAPSHOT_CODENAME")
  if (!nzchar(codename) && Sys.info()[["sysname"]] == "Linux" && file.exists("/etc/os-release")) {
    osr <- readLines("/etc/os-release", warn = FALSE)
    m <- sub("^VERSION_CODENAME=", "", grep("^VERSION_CODENAME=", osr, value = TRUE))
    if (length(m) == 1) codename <- gsub("[\"' ]", "", m)
  }
  # The package manager serves binaries only to clients that identify as R.
  options(HTTPUserAgent = sprintf("R/%s R (%s)", getRversion(),
    paste(getRversion(), R.version$platform, R.version$arch, R.version$os)))
  # "binary" if the index lists prebuilt packages (a "Built" field), "source" if
  # it only lists source packages, "none" if it cannot be read.
  probe <- function(u) tryCatch({
    ap <- available.packages(contriburl = contrib.url(u, type = "source"), fields = "Built")
    if (nrow(ap) == 0) "none" else if (any(!is.na(ap[, "Built"]))) "binary" else "source"
  }, error = function(e) "none", warning = function(w) "none")

  chosen <- NULL
  date <- Sys.getenv("R_SNAPSHOT_DATE")
  if (nzchar(date)) {
    candidates <- c(
      if (nzchar(codename)) sprintf("%s/__linux__/%s/%s", base, codename, date),
      sprintf("%s/%s", base, date)
    )
    # Old snapshots of packages that must be compiled rarely build with the
    # current R (and take very long), so by default a snapshot is used only if
    # its index lists binary builds. R_SNAPSHOT_ALLOW_SOURCE=1 accepts
    # source-only snapshots as well.
    allow_source <- identical(Sys.getenv("R_SNAPSHOT_ALLOW_SOURCE"), "1")
    skipped_source <- FALSE
    for (u in candidates) {
      st <- probe(u)
      if (st == "binary" || (st == "source" && allow_source)) { chosen <- u; break }
      if (st == "source") skipped_source <- TRUE
    }
    if (is.null(chosen)) {
      if (skipped_source)
        message("[RENV] Package snapshot ", date, " has no binary packages (they would be compiled from source); using current packages.")
      else
        message("[RENV] Package snapshot ", date, " is not available; using current packages.")
    } else {
      message("[RENV] Package snapshot: ", chosen)
    }
  }

  # No snapshot in use: on Linux, prefer the package manager's current binaries
  # over the default CRAN mirror, which serves sources (every package would be
  # compiled - minutes per run). Skipped if the repo list already points at a
  # package manager, or when R_BINARY_LATEST=0.
  cur <- unname(repos["CRAN"])
  if (is.null(chosen) && !identical(Sys.getenv("R_BINARY_LATEST"), "0") &&
      !grepl("packagemanager|p3m\\.dev", cur)) {
    if (!nzchar(codename)) {
      message("[RENV] Current binary packages not used: Linux codename unknown (using ", cur, ").")
    } else {
      # A /__linux__/<codename>/ URL serves prebuilt packages where it has them
      # and sources otherwise, so any readable index is an improvement over a
      # source-only mirror; its "Built" field is not required here.
      u <- sprintf("%s/__linux__/%s/latest", base, codename)
      st <- probe(u)
      if (st != "none") {
        chosen <- u
        message("[RENV] Using current binary packages: ", u)
      } else {
        message("[RENV] Current binary packages not used: ", u, " is not readable (using ", cur, ").")
      }
    }
  }
  if (!is.null(chosen)) repos["CRAN"] <- chosen
  options(repos = repos)
})
