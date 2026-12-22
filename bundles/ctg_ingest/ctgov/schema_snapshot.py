"""Snapshot /studies/metadata + /studies/enums into OPS.API_SCHEMA_SNAPSHOTS (only on change)."""

from __future__ import annotations

import hashlib
import json

from .landing import safe
from .records import canonical_json

STRUCTURAL_KEYS = ("path", "piece", "source_type", "type", "is_array")


def flatten_metadata(nodes: list[dict], parent: str = "") -> list[dict]:
    out: list[dict] = []
    for n in nodes:
        path = f"{parent}.{n['name']}" if parent else n["name"]
        ftype = n.get("type") or ""
        out.append(
            {
                "path": path,
                "piece": n.get("piece"),
                "source_type": n.get("sourceType"),
                "type": ftype,
                "is_array": ftype.endswith("[]"),
                "max_chars": n.get("maxChars"),
                "title": n.get("title"),
                "description": n.get("description"),
            }
        )
        out.extend(flatten_metadata(n.get("children") or [], path))
    return out


def flatten_enums(enums: list[dict]) -> dict[str, list[str]]:
    return {e["type"]: sorted(v["value"] for v in e.get("values", [])) for e in enums}


def structure_hash(fields: list[dict], enums: dict[str, list[str]]) -> str:
    """Hash structure only (paths, types, enum values). Description/title edits are not drift."""
    struct = sorted((tuple(f.get(k) for k in STRUCTURAL_KEYS) for f in fields), key=lambda t: t[0])
    return hashlib.sha256(canonical_json({"fields": struct, "enums": enums}).encode()).hexdigest()


def snapshot(session, client, db: str, run_id: str) -> dict:
    db = safe(db, "db")
    fields = flatten_metadata(client.metadata())
    enums = flatten_enums(client.enums())
    h = structure_hash(fields, enums)
    latest = session.sql(
        f"SELECT snapshot_hash FROM {db}.OPS.API_SCHEMA_SNAPSHOTS ORDER BY captured_at DESC LIMIT 1"
    ).collect()
    changed = not latest or latest[0][0] != h
    if changed:
        session.sql(
            f"""INSERT INTO {db}.OPS.API_SCHEMA_SNAPSHOTS (snapshot_hash, captured_at, field_count, fields, run_id)
                SELECT ?, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ, ?, PARSE_JSON(?), ?""",
            params=[h, len(fields), json.dumps({"fields": fields, "enums": enums}), run_id],
        ).collect()
    return {"snapshot_hash": h, "field_count": len(fields), "enum_types": len(enums), "changed": changed}
