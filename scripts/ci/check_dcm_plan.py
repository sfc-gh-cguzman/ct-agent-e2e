#!/usr/bin/env python3
"""Guard a DCM plan: fail on destructive operations unless explicitly allowed.

    python scripts/ci/check_dcm_plan.py dcm/out/plan_result.json [--allow-drop]

plan_result.json shape: {"status", "changeset": [{"type": CREATE|ALTER|DROP,
"object_id": {"domain", "fqn"}, "changes": [{"kind": added|changed|dropped, ...}]}]}.

Blocks DROP of data-bearing objects (TABLE / SCHEMA / DATABASE / STAGE / DYNAMIC TABLE) and
dropped columns on tables. Routine PRs never need either; when one must, the PR carries
the `allow-destructive-dcm` label (mapped to --allow-drop in ci.yml).
"""

from __future__ import annotations

import argparse
import json
import pathlib
import sys
from collections import Counter

DATA_BEARING = {"TABLE", "SCHEMA", "DATABASE", "STAGE", "DYNAMIC_TABLE"}


def dropped_columns(changes) -> list[str]:
    out = []
    for c in changes or []:
        if c.get("kind") == "dropped" and "column" in json.dumps(c).lower():
            out.append(c.get("name") or c.get("attribute_name") or json.dumps(c)[:80])
        for v in c.values():
            if isinstance(v, list):
                out.extend(dropped_columns(v))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("plan")
    ap.add_argument("--allow-drop", action="store_true")
    args = ap.parse_args()
    plan = json.loads(pathlib.Path(args.plan).read_text())
    if plan.get("status") not in ("SUCCESSFUL", "SUCCESS"):
        sys.exit(f"DCM plan status {plan.get('status')}: {plan.get('error')}")

    kinds = Counter()
    destructive = []
    for op in plan.get("changeset", []):
        kind = (op.get("type") or "").upper()
        oid = op.get("object_id") or {}
        domain = (oid.get("domain") or "").upper()
        fqn = oid.get("fqn") or oid.get("name") or "?"
        kinds[(kind, domain)] += 1
        if kind == "DROP" and domain in DATA_BEARING:
            destructive.append(f"DROP {domain} {fqn}")
        if kind == "ALTER" and domain in ("TABLE", "DYNAMIC_TABLE"):
            for col in dropped_columns(op.get("changes")):
                destructive.append(f"ALTER {domain} {fqn}: drop column {col}")

    print("DCM plan summary:")
    for (k, d), n in sorted(kinds.items()):
        print(f"  {k:<7} {d:<20} {n}")
    if destructive:
        print("Destructive operations:")
        for d in destructive:
            print(f"  - {d}")
        if not args.allow_drop:
            sys.exit("refusing: destructive DCM operations (add the 'allow-destructive-dcm' label to proceed)")
    print("plan guard passed")


if __name__ == "__main__":
    main()
