#!/usr/bin/env python3
"""Generate dbt contract YAML for SILVER/GOLD models from the column types of a built stage.

    python scripts/gen_contracts.py --conn my-conn --layer silver

Run after adding or changing a model: build it once (contracts are enforced, so build the
new model with `--vars '{sample_rows: 100}'` after temporarily removing its YAML entry), then
regenerate. Existing hand-written descriptions and tests are preserved; new columns get
defaults. The resulting YAML is the single source of truth for scripts/gen_prod_ddl.py.

Rule: add new columns at the END of a model's SELECT. Contracts are positional on Snowflake
and DCM cannot reorder columns of an existing prod table.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import subprocess

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]

LAYERS = {
    "silver": {"schema": "SILVER_STAGE", "dir": ROOT / "dbt/models/silver", "file": "_silver.yml"},
    "gold": {"schema": "GOLD_STAGE", "dir": ROOT / "dbt/models/gold", "file": "_gold.yml"},
}

COMMON = {
    "id": "Deterministic surrogate key (HASH of the natural JSON path). Stable across rebuilds.",
    "nct_id": "ClinicalTrials.gov identifier (NCT + 8 digits).",
    "version_hash": "SHA-256 of the study JSON (volatile fields removed) this row was built from.",
    "source_loaded_at": "When the source version landed in RAW.STUDY_VERSIONS.",
    "result_group_id": "FK to result_groups.id.",
    "ctgov_group_code": "Group code within the results module (e.g. OG000, BG001, EG002, FG000).",
    "outcome_id": "FK to outcomes.id.",
    "facility_id": "FK to facilities.id.",
    "intervention_id": "FK to interventions.id.",
    "design_group_id": "FK to design_groups.id.",
}

NO_CHILD_FK = {"studies", "study_history", "study_status_events", "study_deletions"}


def snow_json(conn: str, sql: str):
    out = subprocess.run(
        ["snow", "sql", "-c", conn, "--role", "CTG_PIPELINE_ADMIN", "--format", "json", "-q", sql],
        check=True, capture_output=True, text=True,
    ).stdout
    return json.loads(out)


def sf_type(row) -> str:
    t = row["DATA_TYPE"]
    if t == "TEXT":
        return "varchar"
    if t == "NUMBER":
        return f"number({row['NUMERIC_PRECISION']},{row['NUMERIC_SCALE']})"
    return {"TIMESTAMP_NTZ": "timestamp_ntz", "FLOAT": "float", "BOOLEAN": "boolean", "DATE": "date",
            "VARIANT": "variant", "ARRAY": "array", "OBJECT": "object"}.get(t, t.lower())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--conn", required=True)
    ap.add_argument("--db", default="CTG_PROD")
    ap.add_argument("--layer", choices=LAYERS, default="silver")
    args = ap.parse_args()
    cfg = LAYERS[args.layer]

    models = sorted(p.stem for p in cfg["dir"].glob("*.sql") if "materialized='ephemeral'" not in p.read_text())
    rows = snow_json(
        args.conn,
        f"""select table_name, column_name, data_type, numeric_precision, numeric_scale, ordinal_position
            from {args.db}.information_schema.columns where table_schema = '{cfg['schema']}'
            order by table_name, ordinal_position""",
    )
    cols: dict[str, list] = {}
    for r in rows:
        cols.setdefault(r["TABLE_NAME"].lower(), []).append(r)

    yml_path = cfg["dir"] / cfg["file"]
    existing = {}
    if yml_path.exists():
        existing = {m["name"]: m for m in (yaml.safe_load(yml_path.read_text()) or {}).get("models", [])}

    out_models = []
    for m in models:
        if m not in cols:
            raise SystemExit(f"{m} not built in {cfg['schema']}; build it first")
        base, ver = (m.rsplit("_v", 1) + [None])[:2] if re.search(r"_v\d+$", m) else (m, None)
        prev = existing.get(base if ver else m, {})
        prev_cols = {c["name"]: c for c in prev.get("columns", [])}
        entry = {
            "name": base if ver else m,
            "description": prev.get("description", f"AACT-compatible `{m}` table."),
            "config": {"contract": {"enforced": True}},
            "columns": [],
        }
        if "data_tests" in prev:
            entry["data_tests"] = prev["data_tests"]
        for c in cols[m]:
            name = c["COLUMN_NAME"].lower()
            pc = prev_cols.get(name, {})
            col = {"name": name, "data_type": sf_type(c)}
            desc = pc.get("description") or COMMON.get(name)
            if desc:
                col["description"] = desc
            tests = pc.get("data_tests")
            if tests is None:
                tests = []
                if name == "id":
                    tests = ["not_null", "unique"]
                elif name == "nct_id":
                    tests = ["not_null"]
                    if m == "studies":
                        tests.append("unique")
                    elif args.layer == "silver" and m not in NO_CHILD_FK:
                        tests.append({"relationships": {"to": "ref('studies')", "field": "nct_id"}})
            if tests:
                col["data_tests"] = tests
            entry["columns"].append(col)
        if ver:
            # Versioned public model: <base>_v<N>.sql. Keep access/latest_version/versions from the existing YAML.
            entry["access"] = prev.get("access", "public")
            entry["latest_version"] = prev.get("latest_version", int(ver))
            entry["versions"] = prev.get("versions", [{"v": int(ver)}])
        out_models.append(entry)

    yml_path.write_text(
        "# Generated by scripts/gen_contracts.py - edit descriptions/tests freely; types are regenerated.\n"
        + yaml.safe_dump({"version": 2, "models": out_models}, sort_keys=False, width=120)
    )
    print(f"wrote {yml_path} ({len(out_models)} models)")


if __name__ == "__main__":
    main()
