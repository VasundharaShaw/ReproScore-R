# ReproScore-R — execution backend

**Automated repository-level reproducibility assessment for R notebooks (`.ipynb` with an R kernel, `.Rmd`, `.qmd`)**

[![License: GPL-3.0](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)

---

## Overview

This is the bash execution backend of ReproScore-R. It clones a GitHub repository, builds an isolated R package library from what the repository declares, re-executes its R notebooks, and measures how reproducible the results are. Results go to a SQLite database that the scoring layer (`../pipeline/`) turns into RRS / ROS / RCS. In the project it is driven by the GitHub workflow `.github/workflows/score-repo.yml`; it can also be run by hand.

### What it does

1. **Clones** a GitHub repository
2. **Discovers** R notebooks (`src/find_r_notebooks.py`): `.ipynb` with an R kernel, `.Rmd` / `.qmd` with R chunks
3. **Detects** the declared R environment (`renv.lock`, `DESCRIPTION`, `install.R`, `runtime.txt`, in the root, `.binder/` or `binder/`)
4. **Creates** an isolated package library per repository (`~/.repo_rlibs/<repo>`)
5. **Executes** each notebook in the `ir` kernel (`.Rmd` / `.qmd`: converted with jupytext and executed twice)
6. **Compares** the re-run with the stored outputs (`.Rmd` / `.qmd`: run 1 vs. run 2)
7. **Stores** cell-level reproducibility scores and execution outcomes in a SQLite database

---

---

## Running on NFDI JupyterHub (recommended)

1. Go to [hub.nfdi-jupyter.de](https://hub.nfdi-jupyter.de/hub/home)
2. Click **Start Server** and choose **Repo2docker (Binder)**
3. Fill in the form:
   - **Repository URL**: `https://github.com/VasundharaShaw/CPRPMC_test`
   - **Git ref**: `main`
   - **Flavor**: `4GB RAM, 1 vCPU` (minimum recommended)
4. Click **Start** — the environment will build automatically
5. Once JupyterLab opens, launch a terminal and run:

```bash
cd /home/jovyan
bash run.sh
```

---

## Repository Structure

```
CPRPMC_test/
├── run.sh                   # Single entry point — checks deps, launches pipeline
├── binder/                  # repo2docker configuration
├── config/
│   └── config.sh            # Pipeline configuration (paths, settings)
├── data/
│   └── db.sqlite            # Source database (5241 repositories from Sheeba's study)
├── input/                   # Input repo lists for batch mode
├── output/                  # All pipeline outputs (created at runtime)
│   ├── cloned_repos/        # Cloned repositories
│   ├── db/                  # Pipeline results database (output/db/db.sqlite)
│   ├── logs/                # Per-repo execution logs
│   └── comparisons/         # JSON comparison reports
├── src/                     # Shell library functions
│   ├── renv.sh              # R environment setup + notebook execution
│   ├── r_repos.R            # Package repository / runtime.txt snapshot setup
│   ├── find_r_notebooks.py  # What counts as an R notebook
│   ├── repo.sh              # Repository cloning and processing
│   ├── notebooks.sh         # Notebook execution and comparison logic
│   ├── db.sh                # Database operations + schema
│   ├── checks.sh            # Pre-flight validation
│   └── logging.sh           # Logging utilities
├── pipeline/
│   └── main.sh              # Main orchestrator
├── analysis/
│   ├── compare_notebook.py  # Output comparison script
│   ├── analyse_reporesults.ipynb  # Explore results interactively
│   └── nbprocess/           # Notebook processing utilities
├── docs/
│   ├── QUICKSTART.md
│   └── architecture.md
└── tests/
    └── test_pipeline.sh     # Smoke test
```

---

## Usage

Run from `/home/jovyan`:

```bash
bash run.sh
```

`run.sh` checks all dependencies first, then launches the pipeline. You will be prompted to choose a mode:

### Mode 1 — Single repository

Enter a GitHub repository URL directly. You will be asked for:

- **GitHub repo URL** — e.g. `https://github.com/example/repo`
- **Notebook paths** — semicolon-separated paths to R notebooks within the repo (`.ipynb`, `.Rmd`, `.qmd`); leave empty to auto-discover them
- **Setup paths** *(optional, unused for R)*
- **Requirements paths** *(optional, unused for R)*

### Mode 2 — Batch mode

Processes repositories from `data/db.sqlite` (the source database containing 5241 repositories from Sheeba Samuel's original reproducibility study). Results are written to `output/db/db.sqlite` — the source database is never modified.

---

## How Environment Isolation Works

Each repository gets its own package library; the harness (R, Jupyter, IRkernel, renv, remotes, rmarkdown, knitr, jupytext) is injected and shared.

1. Looks for the declaration in this order (each in the root, `.binder/`, `binder/`):
   - `renv.lock` → `renv::restore()`
   - `DESCRIPTION` → `remotes::install_deps()`, then `install.R` if present (Binder order)
   - `install.R` alone
   - nothing → scans the notebooks for `library()` / `require()` / `pkg::fn` and installs those
2. Package repository (`src/r_repos.R`): guarantees a CRAN mirror; on Linux prefers the Posit Package Manager's prebuilt binaries; a `runtime.txt` date selects a snapshot **only if** it offers binaries (otherwise current packages are used and the log says so). `renv.lock` repositories ignore the date.
3. If installing from a snapshot fails, it retries once with current packages.
4. `install.R` files that use `devtools` get it installed first (Binder's base image provides it).
5. Executes all notebooks with `R_LIBS_USER` pointing at the repo library plus the harness libraries
6. Cleans up the library afterwards

Failure types written to the database include `RENV_RESTORE_FAIL`, `DESCRIPTION_INSTALL_FAIL`, `INSTALL_SCRIPT_FAIL`, `HARNESS_MISSING` and per-notebook error categories.

---

## Configuration

Edit `config/config.sh` or set environment variables before running (`NB_CELL_TIMEOUT`, `NB_TIMEOUT`, `R_KERNEL_NAME`, `R_USE_SNAPSHOT`, `R_SNAPSHOT_ALLOW_SOURCE`, `R_BINARY_LATEST`):

```bash
export TARGET_COUNT=20    # Override batch size (default: 10)
bash run.sh
```

See `.env.example` for all available options.

---

## Database

The pipeline uses two separate SQLite databases:

| Database | Path | Purpose |
|---|---|---|
| Source DB | `data/db.sqlite` | Sheeba's original study — 5241 repositories. **Read-only, never modified.** |
| Output DB | `output/db/db.sqlite` | Created fresh by the pipeline. Stores all execution results. |

The output database is created automatically on first run. The following tables are written to `output/db/db.sqlite`:

| Table | Description |
|---|---|
| `repositories` | Repository metadata (URL, notebook count, requirements) |
| `repository_runs` | Per-run status, timestamps, duration |
| `notebook_executions` | Per-notebook execution results and errors |
| `notebook_reproducibility_metrics` | Cell-level reproducibility scores |

### Example queries

```sql
-- Repositories with highest average reproducibility score
SELECT r.repository, AVG(nrm.reproducibility_score) AS avg_score
FROM repositories r
JOIN notebook_reproducibility_metrics nrm ON r.id = nrm.repository_id
GROUP BY r.id
ORDER BY avg_score DESC
LIMIT 10;

-- Most common failure types
SELECT error_type, COUNT(*) AS count
FROM notebook_executions
WHERE execution_status NOT IN ('SUCCESS', 'SUCCESS_WITH_ERRORS')
GROUP BY error_type
ORDER BY count DESC;

-- Success rate by whether repo had a requirements.txt
SELECT
    CASE WHEN requirements IS NOT NULL THEN 'With requirements.txt'
         ELSE 'Without requirements.txt' END AS req_status,
    COUNT(*) AS total,
    SUM(CASE WHEN run_status = 'SUCCESS' THEN 1 ELSE 0 END) AS successful
FROM repositories r
JOIN repository_runs rr ON r.id = rr.repository_id
GROUP BY req_status;
```

To explore results interactively, open `analysis/analyse_reporesults.ipynb` in JupyterLab.

---

## Related Publications

- Samuel, S., & Mietchen, D. (2024). Computational reproducibility of Jupyter notebooks from biomedical publications. *GigaScience*, 13, giad113. [DOI: 10.1093/gigascience/giad113](https://doi.org/10.1093/gigascience/giad113)
- Samuel, S., & Mietchen, D. (2024). FAIR Jupyter: A Knowledge Graph Approach to Semantic Sharing and Granular Exploration of a Computational Notebook Reproducibility Dataset. *TGDK*, 2(2), 4:1–4:24. [DOI: 10.4230/TGDK.2.2.4](https://doi.org/10.4230/TGDK.2.2.4)
- Samuel, S., & Mietchen, D. (2023). Dataset of a study of computational reproducibility of Jupyter notebooks from biomedical publications. *Zenodo*. [DOI: 10.5281/zenodo.8226725](https://doi.org/10.5281/zenodo.8226725)

---

## Acknowledgments

Supported by the **Jupyter4NFDI** project (DFG 567156310), **find.software** (DFG 567156310), **MaRDI** (DFG 460135501), **SeDOA** (DFG 556323977), and **HYP*MOL** (DFG 514664767).

---

## Contact

- **GitHub Issues**: [open an issue](https://github.com/VasundharaShaw/CPRPMC_test/issues)
- **Email**: sheeba.samuel@informatik.tu-chemnitz.de
- **Research Group**: [Distributed and Self-organizing Systems, TU Chemnitz](https://vsr.informatik.tu-chemnitz.de/)
