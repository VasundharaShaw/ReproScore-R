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
local({
  repos <- getOption("repos")
  cran <- if (is.null(repos)) NA_character_ else unname(repos["CRAN"])
  if (is.na(cran) || identical(cran, "@CRAN@"))
    repos <- c(repos[setdiff(names(repos), "CRAN")], CRAN = "https://cloud.r-project.org")

  date <- Sys.getenv("R_SNAPSHOT_DATE")
  if (nzchar(date)) {
    base <- sub("/+$", "", Sys.getenv("R_SNAPSHOT_BASE", "https://packagemanager.posit.co/cran"))
    codename <- Sys.getenv("R_SNAPSHOT_CODENAME")
    candidates <- c(
      if (nzchar(codename)) sprintf("%s/__linux__/%s/%s", base, codename, date),
      sprintf("%s/%s", base, date)
    )
    # The package manager serves binaries only to clients that identify as R.
    options(HTTPUserAgent = sprintf("R/%s R (%s)", getRversion(),
      paste(getRversion(), R.version$platform, R.version$arch, R.version$os)))
    chosen <- NULL
    for (u in candidates) {
      ok <- tryCatch(
        nrow(available.packages(contriburl = contrib.url(u, type = "source"))) > 0,
        error = function(e) FALSE, warning = function(w) FALSE)
      if (isTRUE(ok)) { chosen <- u; break }
    }
    if (is.null(chosen)) {
      message("[RENV] Package snapshot ", date, " is not available; using the default CRAN.")
    } else {
      repos["CRAN"] <- chosen
      message("[RENV] Package snapshot: ", chosen)
    }
  }
  options(repos = repos)
})
