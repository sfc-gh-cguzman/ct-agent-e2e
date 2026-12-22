"""Study hashing + NDJSON envelopes. Pure Python, unit-tested."""

from __future__ import annotations

import copy
import gzip
import hashlib
import io
import json

# Paths whose values change without the record changing. versionHolder is the API snapshot
# date and is identical (today's date) on every study, every day.
VOLATILE_PATHS: tuple[tuple[str, ...], ...] = (("derivedSection", "miscInfoModule", "versionHolder"),)


def nct_id(study: dict) -> str:
    return study["protocolSection"]["identificationModule"]["nctId"]


def strip_volatile(study: dict) -> dict:
    out = copy.deepcopy(study)
    for path in VOLATILE_PATHS:
        node = out
        for key in path[:-1]:
            node = node.get(key) if isinstance(node, dict) else None
            if node is None:
                break
        if isinstance(node, dict):
            node.pop(path[-1], None)
    return out


def canonical_json(obj) -> str:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def version_hash(study: dict) -> str:
    return hashlib.sha256(canonical_json(strip_volatile(study)).encode("utf-8")).hexdigest()


def envelope(study: dict) -> dict:
    return {"nct_id": nct_id(study), "version_hash": version_hash(study), "study": study}


def ndjson_gz(studies: list[dict]) -> io.BytesIO:
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", mtime=0) as gz:
        for s in studies:
            gz.write(canonical_json(envelope(s)).encode("utf-8"))
            gz.write(b"\n")
    buf.seek(0)
    return buf
