#!/usr/bin/env python3
"""Finds the R notebooks of a repository: .ipynb with an R kernel, and .Rmd/.qmd
documents that contain R code chunks. Single source of truth for the shell
pipeline (repo.sh) and the GitHub workflow.

  find_r_notebooks.py DIR            print the notebooks as 'a;b;c' (relative paths)
  find_r_notebooks.py --check FILE   exit 0 if FILE is an R notebook, else 1
"""
import json
import os
import re
import sys

SKIP_DIRS = {".git", ".ipynb_checkpoints", "renv", "packrat", "node_modules",
             ".quarto", "_site", "_book", "site_libs", "_freeze"}
GENERATED_SUFFIXES = ("_output.ipynb", "_first.ipynb", "_src.ipynb")
SOURCE_EXTS = (".rmd", ".qmd")
# an R code chunk fence:  ```{r}   ```{r setup, echo=FALSE}   ```{r, eval=TRUE}
R_CHUNK = re.compile(r"^[ \t]*`{3,}[ \t]*\{[ \t]*r([ \t,}]|$)", re.MULTILINE | re.IGNORECASE)


def is_r_ipynb(path):
    """True if the .ipynb declares an R kernel (kernelspec language/name, language_info)."""
    try:
        with open(path, encoding="utf-8") as f:
            md = json.load(f).get("metadata", {}) or {}
    except Exception:
        return False
    ks = md.get("kernelspec", {}) or {}
    li = md.get("language_info", {}) or {}
    lang = (ks.get("language") or li.get("name") or "").strip().lower()
    return lang == "r" or (ks.get("name") or "").strip().lower() == "ir"


def is_r_source(path):
    """True for an .Rmd/.qmd with at least one R code chunk."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return bool(R_CHUNK.search(f.read()))
    except OSError:
        return False


def is_r_notebook(path):
    low = path.lower()
    if low.endswith(".ipynb"):
        return not low.endswith(GENERATED_SUFFIXES) and is_r_ipynb(path)
    if low.endswith(SOURCE_EXTS):
        return is_r_source(path)
    return False


def discover(root):
    found = []
    for d, dirs, files in os.walk(root):
        dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS)
        for f in sorted(files):
            p = os.path.join(d, f)
            if is_r_notebook(p):
                found.append(os.path.relpath(p, root))
    return sorted(found)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--check":
        sys.exit(0 if is_r_notebook(sys.argv[2]) else 1)
    if len(sys.argv) == 2 and os.path.isdir(sys.argv[1]):
        print(";".join(discover(sys.argv[1])))
        sys.exit(0)
    sys.exit("usage: find_r_notebooks.py DIR | --check FILE")
