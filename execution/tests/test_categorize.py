"""Unit test for R error categorization (no R needed). Run from execution/:
    python3 tests/test_categorize.py
"""
import os, re, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

# Import the function without pulling in the module's heavy dependencies.
src = open(os.path.join(os.path.dirname(__file__), "..", "analysis", "nbprocess", "summary.py")).read()
start = src.index("import re as _re")
end = src.index("def extract_error_from_notebook")
ns = {}
exec(src[start:end], ns)
cat = ns["categorize_error_type"]

CASES = [
    # (ename, evalue, expected)  -- first row is a real IRkernel error
    ("ERROR", "Error in library(thispackagedoesnotexist): there is no package called ‘thispackagedoesnotexist’\n", "DEPENDENCY_ERROR"),
    ("ERROR", "Error: package or namespace load failed for ‘sf’", "DEPENDENCY_ERROR"),
    ("ERROR", "Error in file(file, \"rt\"): cannot open the connection", "FILE_ERROR"),
    ("ERROR", "Error in download.file(url): cannot open URL 'https://x.org/a.csv'", "NETWORK_ERROR"),
    ("ERROR", "Error: cannot allocate vector of size 4.0 Gb", "RESOURCE_ERROR"),
    ("ERROR", "Error in foo(): could not find function \"foo\"", "CODE_ERROR"),
    ("ERROR", "Error: object 'df' not found", "CODE_ERROR"),
    ("ERROR", "Error: something unusual", "OTHER_ERROR"),
    ("ERROR", None, "OTHER_ERROR"),
    ("ModuleNotFoundError", "No module named 'x'", "DEPENDENCY_ERROR"),   # Python still works
    (None, None, "UNKNOWN_ERROR"),
]
bad = 0
for en, ev, want in CASES:
    got = cat(en, ev)
    ok = got == want
    bad += not ok
    print(("PASS" if ok else "FAIL"), en, "->", got, "" if ok else f"(wanted {want})")
sys.exit(1 if bad else 0)
