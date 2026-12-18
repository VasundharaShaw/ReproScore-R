"""Hub executor: .Rmd/.qmd documents are converted, run twice, and compared; plain
notebooks keep working. No server needed: the kernel and the contents API are faked.
Run: python3 execution/tests/test_db_executor_source_docs.py"""
import json, os, sqlite3, sys, tempfile, types
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", ".."))
import nbformat
from execution.bridge import db_executor as dx

RMD = "---\ntitle: t\n---\n\n```{r}\nx <- 2\n```\n\n```{r}\nprint(x * 3)\n```\n"
QMD = "```{r}\n#| echo: false\ny <- 1\n```\n"
state = {"kernels": []}

class FakeKernel:
    """Deterministic 'R kernel': every cell prints its own source length."""
    def __init__(self, base, token, kernel_name, verify):
        state["kernels"].append(kernel_name); self.n = 0
    def start(self, startup_timeout): pass
    def execute(self, code, cell_timeout=300.0):
        self.n += 1
        return ([{"output_type": "stream", "name": "stdout", "text": f"{len(code)}\n"}], True, False)
    def close(self): pass

class FakeResp:
    def __init__(self, payload): self._p = payload
    def raise_for_status(self): pass
    def json(self): return self._p

def fake_get(url, headers=None, params=None, **kw):
    path = url.split("api/contents/")[1]
    if path.endswith(".Rmd"):  return FakeResp({"type": "file", "content": RMD})
    if path.endswith(".qmd"):  return FakeResp({"type": "file", "content": QMD})
    nb = nbformat.v4.new_notebook(); nb.cells = [nbformat.v4.new_code_cell("1+1")]
    nb.cells[0].outputs = [nbformat.v4.new_output("stream", name="stdout", text="old\n")]
    return FakeResp({"type": "notebook", "content": json.loads(nbformat.writes(nb))})

dx._KernelSession = FakeKernel
dx.requests = types.SimpleNamespace(get=fake_get)

fails = 0
def check(name, got, want):
    global fails
    ok = got == want
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else f": got {got!r}, want {want!r}"))
    fails += (not ok)

db = os.path.join(tempfile.mkdtemp(), "exec.sqlite")
summary = dx.run_repo_executions(server_base="http://hub/user/x/", token="t", repo="o/r",
                                 notebook_paths=["a.Rmd", "sub/b.qmd", "n.ipynb"], db_file=db)
rows = {n["notebook"]: n for n in summary["notebooks"]}
check("run status", summary["run_status"], "SUCCESS")
check(".Rmd executed", rows["a.Rmd"]["execution_status"], "SUCCESS")
check(".qmd executed", rows["sub/b.qmd"]["execution_status"], "SUCCESS")
check("plain notebook executed", rows["n.ipynb"]["execution_status"], "SUCCESS")
check(".Rmd deterministic across two runs", rows["a.Rmd"]["reproducibility_score"], 1.0)
check("plain notebook compares with stored outputs (differs from 'old')", rows["n.ipynb"]["reproducibility_score"], 0.0)
check("R kernel requested by default", set(state["kernels"]), {"ir"})
check("two kernels per document, one per notebook", len(state["kernels"]), 2 + 2 + 1)
con = sqlite3.connect(db)
check("code cells counted", con.execute("select total_code_cells from notebook_executions where notebook_name='a.Rmd'").fetchone()[0], 2)
sys.exit(1 if fails else print("ALL PASSED"))
