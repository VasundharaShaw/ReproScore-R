"""Category C/S detectors recognise R projects. Run: python3 pipeline/tests/test_rrs_cs_r.py"""
import json, sys, tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from reproscore.src.scoring.rrs import _SubMetricDetectors as D  # noqa: E402


def repo(files):
    d = Path(tempfile.mkdtemp())
    for name, content in files.items():
        fp = d / name
        fp.parent.mkdir(parents=True, exist_ok=True)
        fp.write_text(content)
    return d


def nb(code, kernel="ir", lang="R"):
    return json.dumps({"metadata": {"kernelspec": {"name": kernel, "language": lang}},
                       "cells": [{"cell_type": "code", "source": code, "outputs": []}]})


LOCK = json.dumps({"R": {"Version": "4.4.1"}, "Packages": {"dplyr": {}, "ggplot2": {}}})
imp = lambda r: D.import_resolvability(r).raw_score
seed = lambda r: D.seed_management(r)[0].raw_score
mask = lambda r: D.silent_failure_masking(r).raw_score

cases = [
    # --- import_resolvability (R) ---
    ("all libs declared in renv.lock",  lambda: imp(repo({"renv.lock": LOCK, "a.R": "library(dplyr)\nggplot2::ggplot()"})), 100),
    ("half undeclared",                 lambda: imp(repo({"renv.lock": LOCK, "a.R": "library(dplyr)\nlibrary(tidyr)"})), 50),
    ("base pkgs ignored",               lambda: imp(repo({"renv.lock": LOCK, "a.R": "library(stats)\nutils::head(1)\nlibrary(dplyr)"})), 100),
    ("character.only ignored",          lambda: imp(repo({"renv.lock": LOCK, "a.R": "library(p, character.only = TRUE)\nlibrary(dplyr)"})), 100),
    ("commented library ignored",       lambda: imp(repo({"renv.lock": LOCK, "a.R": "# library(tidyr)\nlibrary(dplyr)"})), 100),
    ("no spec file, packages used",     lambda: imp(repo({"a.R": "library(dplyr)"})), 0),
    ("DESCRIPTION declares + self",     lambda: imp(repo({"DESCRIPTION": "Package: mypkg\nImports: dplyr\n", "a.R": "library(dplyr)\nlibrary(mypkg)"})), 100),
    ("DESCRIPTION, nothing used",       lambda: imp(repo({"DESCRIPTION": "Package: mypkg\nImports: dplyr\n"})), 100),
    ("R notebook scanned",              lambda: imp(repo({"renv.lock": LOCK, "n.ipynb": nb("library(dplyr)\nlibrary(zoo)")})), 50),
    ("python notebook not scanned as R",lambda: imp(repo({"renv.lock": LOCK, "n.ipynb": nb("library(zoo)", "python3", "python")})), 100),
    ("install.R declares",              lambda: imp(repo({"install.R": "install.packages(c('dplyr','zoo'))", "a.R": "library(zoo)"})), 100),
    ("renv/library files skipped",      lambda: imp(repo({"renv.lock": LOCK, "renv/library/x/y.R": "library(zzz)", "a.R": "library(dplyr)"})), 100),
    # --- python behaviour unchanged ---
    ("python only, declared",           lambda: imp(repo({"requirements.txt": "numpy==1.0\n", "a.py": "import numpy\n"})), 100),
    ("python only, undeclared",         lambda: imp(repo({"requirements.txt": "numpy==1.0\n", "a.py": "import numpy\nimport pandas\n"})), 50),
    # --- seed_management ---
    ("rnorm with set.seed",             lambda: seed(repo({"a.R": "set.seed(1)\nx <- rnorm(10)"})), 100),
    ("rnorm without seed",              lambda: seed(repo({"a.R": "x <- rnorm(10)"})), 0),
    ("runif without seed in Rmd",       lambda: seed(repo({"a.Rmd": "```{r}\nx <- runif(3)\n```"})), 0),
    ("withr::with_seed counts",         lambda: seed(repo({"a.R": "withr::with_seed(1, rnorm(3))"})), 100),
    ("no randomness",                   lambda: seed(repo({"a.R": "x <- 1:10"})), 100),
    # --- silent_failure_masking ---
    ("R try silent",                    lambda: mask(repo({"a.R": "r <- try(f(), silent = TRUE)"})), 0),
    ("R tryCatch error NULL",           lambda: mask(repo({"a.R": "tryCatch(f(), error = function(e) NULL)"})), 0),
    ("R tryCatch handled",              lambda: mask(repo({"a.R": "tryCatch(f(), error = function(e) stop('bad: ', e))"})), 100),
    ("R notebook masked",               lambda: mask(repo({"n.ipynb": nb("try(f(), silent=TRUE)")})), 0),
    ("python bare except",              lambda: mask(repo({"a.py": "try:\n    f()\nexcept:\n    pass\n"})), 0),
]

fails = 0
for name, fn, want in cases:
    got = round(fn())
    ok = got == want
    fails += not ok
    print(("PASS " if ok else "FAIL ") + f"{name}: got {got}, want {want}")
sys.exit(1 if fails else 0)
