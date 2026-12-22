#!/usr/bin/env python3
"""Slim CI selection: models changed vs. the base branch, plus their parents and children.

    python scripts/ci/state_select.py --base-dir /path/to/main/checkout

Runs `dbt parse` (no warehouse connection) in both checkouts, then
`dbt ls --select +state:modified+ --state <base>/target`. Prints a space-separated
selector for pr_env.sh build, or nothing when no model changed. Ancestors are included
because a PR env has no stage slices for unmodified parents.
"""

from __future__ import annotations

import argparse
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]


def dbt(args: list[str], project: pathlib.Path) -> str:
    env = {**os.environ, "DBT_DATABASE": os.environ.get("DBT_DATABASE", "CTG_PROD"),
           "DBT_ROLE": os.environ.get("DBT_ROLE", "CTG_PIPELINE_ADMIN")}
    exe = os.environ.get("DBT", "dbt")
    res = subprocess.run([exe, *args, "--project-dir", str(project), "--profiles-dir", str(project), "--quiet"],
                         env=env, capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit(f"dbt {' '.join(args)} failed:\n{res.stdout}\n{res.stderr}")
    return res.stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-dir", required=True, help="checkout of the base branch (repo root)")
    args = ap.parse_args()
    base = pathlib.Path(args.base_dir) / "dbt"
    head = ROOT / "dbt"
    dbt(["parse"], base)
    dbt(["parse"], head)
    out = dbt(["ls", "--resource-type", "model", "--output", "name",
               "--select", "+state:modified+", "--state", str(base / "target")], head)
    names = sorted({line.strip() for line in out.splitlines() if line.strip() and " " not in line.strip()})
    print(" ".join(names))


if __name__ == "__main__":
    main()
