"""Category E (environment) detectors recognise R projects. Run: python3 pipeline/tests/test_rrs_env_r.py"""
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


LOCK = json.dumps({"R": {"Version": "4.4.1"}, "Packages": {"praise": {"Package": "praise"}}})
DESC_CONSTRAINED = "Package: x\nDepends: R (>= 3.2.0)\nImports: repr (>= 0.4.1),\n    IRdisplay,\n    jsonlite\n"
DESC_PINNED = "Package: x\nImports: a (== 1.0), b (== 2.0)\n"

cases = [
    ("renv.lock pins deps",            lambda: D.dep_pinning(repo({"renv.lock": LOCK})).raw_score, 100),
    ("renv.lock in .binder",           lambda: D.dep_pinning(repo({".binder/renv.lock": LOCK})).raw_score, 100),
    ("DESCRIPTION all pinned",         lambda: D.dep_pinning(repo({"DESCRIPTION": DESC_PINNED})).raw_score, 80),
    ("DESCRIPTION constrained (1/3)",  lambda: D.dep_pinning(repo({"DESCRIPTION": DESC_CONSTRAINED})).raw_score, 53),
    ("DESCRIPTION no versions",        lambda: D.dep_pinning(repo({"DESCRIPTION": "Package: x\nImports: a, b\n"})).raw_score, 20),
    ("install.R with install_version", lambda: D.dep_pinning(repo({"install.R": "remotes::install_version('a','1.0')"})).raw_score, 60),
    ("install.R unpinned",             lambda: D.dep_pinning(repo({"install.R": "install.packages('a')"})).raw_score, 20),
    ("nothing",                        lambda: D.dep_pinning(repo({"README.md": "x"})).raw_score, 0),
    ("bootstrap renv/activate.R",      lambda: D.env_bootstrap(repo({"renv/activate.R": "x"})).raw_score, 100),
    ("bootstrap install.R",            lambda: D.env_bootstrap(repo({"install.R": "x"})).raw_score, 100),
    ("bootstrap README renv::restore", lambda: D.env_bootstrap(repo({"README.md": "run renv::restore()"})).raw_score, 80),
    ("bootstrap none",                 lambda: D.env_bootstrap(repo({"README.md": "hello"})).raw_score, 0),
    ("version from renv.lock",         lambda: D.python_version_declared(repo({"renv.lock": LOCK})).raw_score, 100),
    ("version from DESCRIPTION",       lambda: D.python_version_declared(repo({"DESCRIPTION": DESC_CONSTRAINED})).raw_score, 100),
    ("version from .binder/runtime",   lambda: D.python_version_declared(repo({".binder/runtime.txt": "r-4.3-2023-10-01"})).raw_score, 100),
    ("version none",                   lambda: D.python_version_declared(repo({"README.md": "x"})).raw_score, 0),
]

fails = 0
for name, fn, want in cases:
    got = fn()
    ok = got == want
    fails += not ok
    print(("PASS " if ok else "FAIL ") + f"{name}: got {got}, want {want}")
sys.exit(1 if fails else 0)
