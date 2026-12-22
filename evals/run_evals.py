#!/usr/bin/env python3
"""AI eval gate: Cortex Search recall@K and semantic-view consistency.

    python evals/run_evals.py [--conn my-conn] [--db CTG_PROD] [--git-sha abc123] [--gate]

* search_recall_at_10  - fraction of labeled queries (evals/search_recall.csv) whose expected
                         NCT ID is in the top 10 results of SHARE.CTG_STUDY_SEARCH.
* sv_consistency       - fraction of semantic-view metrics (evals/sv_checks.yml) that equal
                         the same number computed directly on SILVER/GOLD tables.

Results are appended to OPS.EVAL_RESULTS. With --gate, exits non-zero if a metric is below
its threshold or regresses more than --max-regression vs the last PROD baseline.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import pathlib
import subprocess
import sys

import yaml

HERE = pathlib.Path(__file__).resolve().parent
# Floors for --gate. search_recall_at_10 on 2026-10-10 = 0.80 (12/15). q01-q12 are descriptive
# queries (9/12 hit; misses q08/q09/q11 are broad topics with many near-duplicate trials);
# q13-q15 are acronym lookups (SPRINT, COAPT, CONSTELLATION), enabled by the acronym in doc_text.
THRESHOLDS = {"search_recall_at_10": 0.70, "sv_consistency": 1.0}


def sql(conn: str | None, q: str):
    conn_args = ["-c", conn] if conn else ["-x"]
    out = subprocess.run(
        ["snow", "sql", *conn_args, "--role", os.environ.get("CTG_ROLE", "CTG_PIPELINE_ADMIN"),
         "--format", "json", "-q", q],
        check=True, capture_output=True, text=True,
    ).stdout
    return json.loads(out)


def lit(s: str) -> str:
    return "'" + s.replace("\\", "\\\\").replace("'", "''") + "'"


def search_recall(conn: str, db: str, k: int = 10) -> tuple[float, list]:
    rows = list(csv.DictReader((HERE / "search_recall.csv").open()))
    details = []
    for r in rows:
        req = {"query": r["query"], "columns": ["nct_id"], "limit": k}
        if r["filter_json"]:
            req["filter"] = json.loads(r["filter_json"])
        res = sql(conn, f"""SELECT f.value:nct_id::VARCHAR AS nct_id
            FROM TABLE(FLATTEN(PARSE_JSON(SNOWFLAKE.CORTEX.SEARCH_PREVIEW(
                '{db}.SHARE.CTG_STUDY_SEARCH', {lit(json.dumps(req))}))['results'])) f""")
        got = [x["NCT_ID"] for x in res]
        rank = got.index(r["expected_nct_id"]) + 1 if r["expected_nct_id"] in got else None
        details.append({"query_id": r["query_id"], "expected": r["expected_nct_id"], "rank": rank})
    return sum(1 for d in details if d["rank"]) / len(details), details


def sv_consistency(conn: str, db: str) -> tuple[float, list]:
    checks = yaml.safe_load((HERE / "sv_checks.yml").read_text())["checks"]
    details = []
    for c in checks:
        sv = sql(conn, c["semantic_view_sql"].replace("{db}", db))
        ref = sql(conn, c["reference_sql"].replace("{db}", db))
        a = [list(r.values()) for r in sv]
        b = [list(r.values()) for r in ref]
        details.append({"name": c["name"], "ok": a == b, "semantic_view": a[:5], "reference": b[:5]})
    return sum(1 for d in details if d["ok"]) / len(details), details


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--conn", help="snow connection name (default: -x temporary connection from env)")
    ap.add_argument("--db", default="CTG_PROD")
    ap.add_argument("--role", default="CTG_PIPELINE_ADMIN")
    ap.add_argument("--git-sha", default="local")
    ap.add_argument("--environment", default="prod")
    ap.add_argument("--gate", action="store_true")
    ap.add_argument("--max-regression", type=float, default=0.10)
    args = ap.parse_args()
    os.environ["CTG_ROLE"] = args.role

    results = {}
    results["search_recall_at_10"], d1 = search_recall(args.conn, args.db)
    results["sv_consistency"], d2 = sv_consistency(args.conn, args.db)
    details = {"search_recall_at_10": d1, "sv_consistency": d2}

    baseline = {r["METRIC"]: r["VALUE"] for r in sql(args.conn, f"""
        SELECT metric, value FROM {args.db}.OPS.EVAL_RESULTS WHERE environment = 'prod'
        QUALIFY ROW_NUMBER() OVER (PARTITION BY metric ORDER BY evaluated_at DESC) = 1""")}

    for metric, value in results.items():
        payload = json.dumps(details[metric])
        sql(args.conn, f"""INSERT INTO {args.db}.OPS.EVAL_RESULTS
            (eval_name, git_sha, environment, metric, value, details, evaluated_at)
            SELECT 'ctg_ai_evals', {lit(args.git_sha)}, {lit(args.environment)}, {lit(metric)}, {value},
                   PARSE_JSON({lit(payload)}), CURRENT_TIMESTAMP()::TIMESTAMP_NTZ""")
        print(f"{metric}: {value:.3f} (threshold {THRESHOLDS[metric]}, prod baseline {baseline.get(metric)})")

    if args.gate:
        failed = [m for m, v in results.items()
                  if v < THRESHOLDS[m] or (m in baseline and v < float(baseline[m]) - args.max_regression)]
        if failed:
            print(json.dumps(details, indent=2))
            sys.exit(f"eval gate failed: {failed}")
        print("eval gate passed")


if __name__ == "__main__":
    main()
