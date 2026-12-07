"""Category D (documentation) detectors recognise R projects. Run: python3 pipeline/tests/test_rrs_d_r.py"""
import sys, tempfile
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


doc = lambda r: round(D.docstring_coverage(r).raw_score)
inst = lambda r: D.install_instructions(r).raw_score
use = lambda r: D.usage_examples(r).raw_score
entry = lambda r: D.execution_entry_point(r).raw_score
reuse = lambda r: D.reuse_metadata(r).raw_score

ROXY = "#' Add\n#' @param x number\nadd <- function(x) x\n"
cases = [
    # docstring_coverage
    ("roxygen in all R files",        lambda: doc(repo({"R/a.R": ROXY, "R/b.R": ROXY})), 100),
    ("roxygen in half the R files",   lambda: doc(repo({"R/a.R": ROXY, "R/b.R": "f <- function() 1\n"})), 50),
    ("no roxygen, no man",            lambda: doc(repo({"R/a.R": "f <- function() 1\n"})), 0),
    ("man/*.Rd lifts to >= 70",       lambda: doc(repo({"R/a.R": "f <- function() 1\n", "man/f.Rd": "\\name{f}"})), 70),
    ("tests/ R files ignored",        lambda: doc(repo({"R/a.R": ROXY, "tests/testthat/test-a.R": "test_that('x', {})\n"})), 100),
    ("only R notebooks => neutral",   lambda: doc(repo({"README.md": "x"})), 50),
    ("python docstrings unchanged",   lambda: doc(repo({"a.py": 'def f():\n    """Doc."""\n    pass\n'})), 100),
    # install_instructions
    ("README renv::restore",          lambda: inst(repo({"README.md": "Run `renv::restore()`"})), 100),
    ("README Rscript install.R",      lambda: inst(repo({"README.md": "Run `Rscript install.R`"})), 100),
    ("README install.packages",       lambda: inst(repo({"README.md": "install.packages('x')"})), 70),
    ("README install_github",         lambda: inst(repo({"README.md": "devtools::install_github('a/b')"})), 70),
    ("README pip unchanged",          lambda: inst(repo({"README.md": "pip install -r requirements.txt"})), 100),
    # usage_examples
    ("vignettes dir",                 lambda: use(repo({"vignettes/intro.Rmd": "x"})), 30),
    ("example-notebooks dir",         lambda: use(repo({"example-notebooks/a.ipynb": "{}"})), 30),
    # execution_entry_point
    ("run.R",                         lambda: entry(repo({"run.R": "x"})), 100),
    ("_targets.R",                    lambda: entry(repo({"_targets.R": "x"})), 100),
    ("no entry",                      lambda: entry(repo({"README.md": "x"})), 0),
    # reuse_metadata
    ("DESCRIPTION License field",     lambda: reuse(repo({"DESCRIPTION": "Package: x\nLicense: MIT + file LICENSE\n"})), 40),
    ("DESCRIPTION License + CITATION",lambda: reuse(repo({"DESCRIPTION": "Package: x\nLicense: GPL-3\n", "inst/CITATION": "x"})), 70),
    ("LICENSE file not double counted",lambda: reuse(repo({"LICENSE": "x", "DESCRIPTION": "Package: x\nLicense: MIT\n"})), 40),
    ("nothing",                       lambda: reuse(repo({"README.md": "x"})), 0),
]
fails = 0
for name, fn, want in cases:
    got = fn()
    ok = got == want
    fails += not ok
    print(("PASS " if ok else "FAIL ") + f"{name}: got {got}, want {want}")
sys.exit(1 if fails else 0)
