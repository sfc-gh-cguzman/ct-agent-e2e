"""Weekly reconcile: tombstone studies that vanished from the API, re-land studies we are
missing (or that were tombstoned and came back), prune old landing files."""

from __future__ import annotations

import logging
import re

from . import landing
from .landing import safe

log = logging.getLogger(__name__)

MIN_COVERAGE = 0.98  # refuse to tombstone if the API list looks truncated


def fetch_all_ids(client) -> list[str]:
    ids: list[str] = []
    for page in client.iter_study_pages(fields="NCTId", page_size=1000):
        ids.extend(s["protocolSection"]["identificationModule"]["nctId"] for s in page.studies)
    return ids


def reconcile(session, client, db: str, run_id: str, landing_retention_days: int = 14) -> dict:
    db = safe(db, "db")
    api_ids = fetch_all_ids(client)
    expected = client.total_studies()
    if len(set(api_ids)) < MIN_COVERAGE * expected:
        raise RuntimeError(f"reconcile aborted: API id list {len(set(api_ids))} < {MIN_COVERAGE:.0%} of /stats/size {expected}")

    tmp = f"{db}.OPS.RECONCILE_API_IDS"
    session.create_dataframe([[i] for i in sorted(set(api_ids))], schema=["NCT_ID"]).write.mode(
        "overwrite"
    ).save_as_table(tmp, table_type="temporary")

    active = session.sql(f"SELECT COUNT(*) FROM {db}.RAW.STUDY_CURRENT WHERE NOT is_deleted").collect()[0][0]
    to_delete = session.sql(
        f"""SELECT COUNT(*) FROM {db}.RAW.STUDY_CURRENT c
            WHERE NOT c.is_deleted AND NOT EXISTS (SELECT 1 FROM {tmp} a WHERE a.nct_id = c.nct_id)"""
    ).collect()[0][0]
    if active and to_delete > 0.02 * active:
        raise RuntimeError(f"reconcile aborted: would tombstone {to_delete} of {active} active studies (>2%)")

    session.sql("BEGIN").collect()
    try:
        session.sql(
            f"""
            INSERT INTO {db}.RAW.STUDY_VERSIONS
                (nct_id, version_hash, last_update_post_date, first_post_date, is_deleted, payload, run_id, src_file, loaded_at)
            SELECT c.nct_id, 'DELETED', c.last_update_post_date, c.first_post_date, TRUE, NULL, ?, NULL,
                   CURRENT_TIMESTAMP()::TIMESTAMP_NTZ
            FROM {db}.RAW.STUDY_CURRENT c
            WHERE NOT c.is_deleted AND NOT EXISTS (SELECT 1 FROM {tmp} a WHERE a.nct_id = c.nct_id)
            """,
            params=[run_id],
        ).collect()
        tombstoned = landing.merge_current(session, db, run_id)
        session.sql("COMMIT").collect()
    except Exception:
        session.sql("ROLLBACK").collect()
        raise

    # Studies the API has that we don't (missed by date filters) or that came back after a tombstone.
    missing = [
        r[0]
        for r in session.sql(
            f"""SELECT a.nct_id FROM {tmp} a
                LEFT JOIN {db}.RAW.STUDY_CURRENT c ON c.nct_id = a.nct_id
                WHERE c.nct_id IS NULL OR c.is_deleted"""
        ).collect()
    ]
    relanded = {"rows_fetched": 0, "rows_new_versions": 0}
    if missing:
        relanded_run = f"{run_id}-reland"
        prefix = landing.stage_prefix(db, "reconcile", relanded_run)
        n = 0
        for i in range(0, len(missing), 200):
            for page in client.iter_study_pages(ids=missing[i : i + 200], page_size=200):
                if page.studies:
                    n += 1
                    landing.put_page(session, prefix, n, page.studies)
        if n:
            relanded = landing.load_run(session, db, relanded_run, prefix)

    pruned = prune_landing(session, db, landing_retention_days)
    return {
        "api_ids": len(set(api_ids)),
        "api_total": expected,
        "tombstoned": tombstoned,
        "missing_or_resurrected": len(missing),
        "relanded": relanded,
        "landing_prefixes_pruned": pruned,
    }


def prune_landing(session, db: str, retention_days: int) -> int:
    session.sql(f"ALTER STAGE {db}.RAW.LANDING REFRESH").collect()
    prefixes = session.sql(
        f"""SELECT DISTINCT REGEXP_SUBSTR(relative_path, '^[^/]+/dt=[0-9-]+') AS p
            FROM DIRECTORY(@{db}.RAW.LANDING)
            WHERE TRY_TO_DATE(REGEXP_SUBSTR(relative_path, 'dt=([0-9-]+)', 1, 1, 'e'))
                  < DATEADD(day, -{int(retention_days)}, CURRENT_DATE())"""
    ).collect()
    removed = 0
    for (p,) in prefixes:
        if p and _PREFIX.match(p):
            session.sql(f"REMOVE @{db}.RAW.LANDING/{p}/").collect()
            removed += 1
    return removed


_PREFIX = re.compile(r"^[a-z_]+/dt=\d{4}-\d{2}-\d{2}$")
