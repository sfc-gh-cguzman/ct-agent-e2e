"""OPS.INGEST_WATERMARK and OPS.RUN_LOG helpers.

Rows are passed as a single JSON bind and cast in SQL: Snowpark binds Python None as the
string 'None', which breaks typed columns."""

from __future__ import annotations

import json

from .landing import safe

SOURCE = "ctgov_studies"


def _j(obj) -> str:
    return json.dumps(obj, default=lambda v: v.isoformat() if hasattr(v, "isoformat") else str(v))


def read_watermark(session, db: str) -> dict | None:
    rows = session.sql(
        f"""SELECT last_update_post_date, api_data_timestamp
            FROM {safe(db, 'db')}.OPS.INGEST_WATERMARK WHERE source = ?""",
        params=[SOURCE],
    ).collect()
    if not rows:
        return None
    return {"last_update_post_date": rows[0][0], "api_data_timestamp": rows[0][1]}


def advance_watermark(session, db: str, run_id: str, last_update, api_ts) -> None:
    """Never moves backwards: GREATEST() against the stored value (NULLs ignored)."""
    session.sql(
        f"""
        MERGE INTO {safe(db, 'db')}.OPS.INGEST_WATERMARK w
        USING (
            SELECT j:source::VARCHAR AS source, j:lupd::DATE AS lupd,
                   j:api_ts::TIMESTAMP_NTZ AS api_ts, j:run_id::VARCHAR AS run_id
            FROM (SELECT PARSE_JSON(?) AS j)
        ) s
        ON w.source = s.source
        WHEN MATCHED THEN UPDATE SET
            last_update_post_date = GREATEST(COALESCE(w.last_update_post_date, s.lupd),
                                             COALESCE(s.lupd, w.last_update_post_date)),
            api_data_timestamp = GREATEST(COALESCE(w.api_data_timestamp, s.api_ts),
                                          COALESCE(s.api_ts, w.api_data_timestamp)),
            run_id = s.run_id, updated_at = CURRENT_TIMESTAMP()::TIMESTAMP_NTZ
        WHEN NOT MATCHED THEN INSERT (source, last_update_post_date, api_data_timestamp, run_id, updated_at)
            VALUES (s.source, s.lupd, s.api_ts, s.run_id, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ)
        """,
        params=[_j({"source": SOURCE, "lupd": last_update, "api_ts": api_ts, "run_id": run_id})],
    ).collect()


def log_run(session, db: str, row: dict) -> None:
    session.sql(
        f"""
        INSERT INTO {safe(db, 'db')}.OPS.RUN_LOG
            (run_id, component, mode, status, started_at, ended_at, api_data_timestamp,
             api_count_total, pages, rows_fetched, rows_new_versions, details)
        SELECT j:run_id::VARCHAR, j:component::VARCHAR, j:mode::VARCHAR, j:status::VARCHAR,
               j:started_at::TIMESTAMP_NTZ, j:ended_at::TIMESTAMP_NTZ, j:api_data_timestamp::TIMESTAMP_NTZ,
               j:api_count_total::NUMBER, j:pages::NUMBER, j:rows_fetched::NUMBER, j:rows_new_versions::NUMBER,
               j:details
        FROM (SELECT PARSE_JSON(?) AS j)
        """,
        params=[_j(row)],
    ).collect()
