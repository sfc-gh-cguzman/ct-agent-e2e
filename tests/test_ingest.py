import io
import json
import sys
import urllib.error
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bundles" / "ctg_ingest"))

from ctgov import records, schema_snapshot
from ctgov.client import CtgovClient, CtgovError, first_post_filter, last_update_filter
from ctgov.landing import safe, stage_prefix


def study(nct="NCT00000001", lupd="2026-10-01", version_holder="2026-10-09", status="RECRUITING"):
    return {
        "protocolSection": {
            "identificationModule": {"nctId": nct, "briefTitle": "T"},
            "statusModule": {"overallStatus": status, "lastUpdatePostDateStruct": {"date": lupd}},
        },
        "derivedSection": {"miscInfoModule": {"versionHolder": version_holder}},
        "hasResults": False,
    }


# ---------------------------------------------------------------- records ----

def test_version_hash_ignores_version_holder():
    # versionHolder = API snapshot date; changes daily on every study.
    assert records.version_hash(study(version_holder="2026-10-08")) == records.version_hash(study(version_holder="2026-10-09"))


def test_version_hash_detects_real_change():
    assert records.version_hash(study(status="RECRUITING")) != records.version_hash(study(status="COMPLETED"))


def test_version_hash_independent_of_key_order():
    a = study()
    b = json.loads(json.dumps(a, sort_keys=True))
    b = {k: b[k] for k in reversed(list(b))}
    assert records.version_hash(a) == records.version_hash(b)


def test_strip_volatile_does_not_mutate_input():
    s = study()
    records.strip_volatile(s)
    assert s["derivedSection"]["miscInfoModule"]["versionHolder"] == "2026-10-09"


def test_strip_volatile_tolerates_missing_path():
    s = study()
    del s["derivedSection"]
    assert records.version_hash(s)


def test_ndjson_gz_roundtrip():
    import gzip

    buf = records.ndjson_gz([study("NCT1"), study("NCT2")])
    lines = gzip.decompress(buf.read()).decode().splitlines()
    env = [json.loads(x) for x in lines]
    assert [e["nct_id"] for e in env] == ["NCT1", "NCT2"]
    assert env[0]["version_hash"] == records.version_hash(study("NCT1"))
    assert env[0]["study"]["protocolSection"]["identificationModule"]["nctId"] == "NCT1"


def test_ndjson_gz_deterministic():
    assert records.ndjson_gz([study()]).read() == records.ndjson_gz([study()]).read()


# ----------------------------------------------------------------- client ----

class FakeResp(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


def http_error(code, retry_after=None):
    headers = {"Retry-After": str(retry_after)} if retry_after else {}
    return urllib.error.HTTPError("u", code, "err", headers, io.BytesIO(b"x"))


def make_client(responses, sleeps):
    it = iter(responses)

    def opener(req, timeout):
        r = next(it)
        if isinstance(r, Exception):
            raise r
        opener.urls.append(req.full_url)
        return FakeResp(json.dumps(r).encode())

    opener.urls = []
    return CtgovClient(opener=opener, sleep=sleeps.append, backoff_base_s=1, max_retries=3), opener


def test_paging_follows_token_and_stops():
    sleeps = []
    c, op = make_client(
        [
            {"totalCount": 3, "studies": [study("NCT1"), study("NCT2")], "nextPageToken": "abc"},
            {"studies": [study("NCT3")]},
        ],
        sleeps,
    )
    pages = list(c.iter_study_pages(filter_advanced=last_update_filter("2026-10-01"), page_size=2))
    assert [len(p.studies) for p in pages] == [2, 1]
    assert pages[0].total_count == 3
    assert "countTotal=true" in op.urls[0] and "countTotal" not in op.urls[1]
    assert "pageToken=abc" in op.urls[1]


def test_retry_honors_retry_after_on_429():
    sleeps = []
    c, _ = make_client([http_error(429, retry_after=7), {"studies": []}], sleeps)
    list(c.iter_study_pages())
    assert sleeps == [7.0]
    assert c.retries == 1


def test_retry_backoff_on_503_then_gives_up():
    sleeps = []
    c, _ = make_client([http_error(503)] * 5, sleeps)
    with pytest.raises(CtgovError):
        c.version()
    assert len(sleeps) == 3


def test_non_retryable_status_fails_fast():
    sleeps = []
    c, _ = make_client([http_error(400)], sleeps)
    with pytest.raises(CtgovError):
        c.version()
    assert sleeps == []


def test_filters():
    assert last_update_filter("2026-10-01") == "AREA[LastUpdatePostDate]RANGE[2026-10-01,MAX]"
    assert first_post_filter("MIN", "2007-12-31") == "AREA[StudyFirstPostDate]RANGE[MIN,2007-12-31]"


# ---------------------------------------------------------------- landing ----

@pytest.mark.parametrize("bad", ["x'; DROP TABLE t; --", "a b", "db/../x", ""])
def test_safe_rejects_injection(bad):
    with pytest.raises(ValueError):
        safe(bad, "x")


def test_stage_prefix_shape():
    p = stage_prefix("CTG_PROD", "backfill", "run-1", "MIN_2007-12-31")
    assert p.startswith("@CTG_PROD.RAW.LANDING/backfill/dt=")
    assert p.endswith("/run=run-1/partition=MIN_2007-12-31")


# --------------------------------------------------------- schema snapshot ----

META = [
    {"name": "protocolSection", "piece": "ProtocolSection", "sourceType": "STRUCT", "type": "ProtocolSection",
     "children": [{"name": "identificationModule", "piece": "IdentificationModule", "sourceType": "STRUCT",
                   "type": "IdentificationModule",
                   "children": [{"name": "nctId", "piece": "NCTId", "sourceType": "TEXT", "type": "nct", "maxChars": 11,
                                 "description": "id"},
                                {"name": "nctIdAliases", "piece": "NCTIdAlias", "sourceType": "TEXT", "type": "nct[]"}]}]}
]


def test_flatten_metadata_paths_and_arrays():
    f = {x["path"]: x for x in schema_snapshot.flatten_metadata(META)}
    assert set(f) == {"protocolSection", "protocolSection.identificationModule",
                      "protocolSection.identificationModule.nctId", "protocolSection.identificationModule.nctIdAliases"}
    assert f["protocolSection.identificationModule.nctIdAliases"]["is_array"] is True
    assert f["protocolSection.identificationModule.nctId"]["max_chars"] == 11


def test_structure_hash_ignores_descriptions_but_not_types():
    base = schema_snapshot.flatten_metadata(META)
    edited = [dict(x, description="changed") for x in base]
    retyped = [dict(x, type="TEXT") if x["path"].endswith("nctId") else x for x in base]
    h = schema_snapshot.structure_hash(base, {})
    assert schema_snapshot.structure_hash(edited, {}) == h
    assert schema_snapshot.structure_hash(retyped, {}) != h
    assert schema_snapshot.structure_hash(base, {"Phase": ["PHASE1"]}) != h


def test_flatten_enums_sorted():
    e = schema_snapshot.flatten_enums([{"type": "Phase", "values": [{"value": "PHASE2"}, {"value": "PHASE1"}]}])
    assert e == {"Phase": ["PHASE1", "PHASE2"]}
