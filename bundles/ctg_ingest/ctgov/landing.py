"""Stage writes, COPY, and the hash-dedup load into RAW.STUDY_VERSIONS / STUDY_CURRENT."""

from __future__ import annotations

import logging
import re
from datetime import UTC, datetime

from . import records

log = logging.getLogger(__name__)

_SAFE = re.compile(r"^[A-Za-z0-9_\-.:]+$")


def safe(value: str, what: str) -> str:
    """Identifiers and path segments are interpolated into SQL; allow-list them."""
    if not _SAFE.match(value):
        raise ValueError(f"unsafe {what}: {value!r}")
    return value


def stage_prefix(db: str, mode: str, run_id: str, partition: str | None = None) -> str:
    dt = datetime.now(UTC).strftime("%Y-%m-%d")
    part = f"/partition={safe(partition, 'partition')}" if partition else ""
    return f"@{safe(db, 'db')}.RAW.LANDING/{safe(mode, 'mode')}/dt={dt}/run={safe(run_id, 'run_id')}{part}"


def put_page(session, prefix: str, page_number: int, studies: list[dict]) -> str:
    path = f"{prefix}/part-{page_number:05d}.json.gz"
    session.file.put_stream(records.ndjson_gz(studies), path, auto_compress=False, overwrite=True)
    return path


def load_run(session, db: str, run_id: str, prefix: str) -> dict:
    """COPY the run's files into the buffer, then insert new versions + refresh current,
    atomically. Returns counts. Safe to retry: COPY load history skips loaded files and the
    version insert only takes hashes that differ from STUDY_CURRENT."""
    db = safe(db, "db")
    run_id = safe(run_id, "run_id")
    session.sql(
        f"""
        COPY INTO {db}.RAW.LANDING_BUFFER (run_id, src_file, src_row, payload, loaded_at)
        FROM (
            SELECT '{run_id}', METADATA$FILENAME, METADATA$FILE_ROW_NUMBER, $1,
                   CURRENT_TIMESTAMP()::TIMESTAMP_NTZ
            FROM {prefix}/
        )
        FILE_FORMAT = (FORMAT_NAME = '{db}.RAW.NDJSON_GZ')
        ON_ERROR = ABORT_STATEMENT
        """
    ).collect()

    fetched = session.sql(
        f"SELECT COUNT(*) FROM {db}.RAW.LANDING_BUFFER WHERE run_id = ?", params=[run_id]
    ).collect()[0][0]

    session.sql("BEGIN").collect()
    try:
        session.sql(
            f"""
            INSERT INTO {db}.RAW.STUDY_VERSIONS
                (nct_id, version_hash, last_update_post_date, first_post_date, is_deleted,
                 payload, run_id, src_file, loaded_at)
            WITH b AS (
                SELECT payload:nct_id::VARCHAR AS nct_id,
                       payload:version_hash::VARCHAR AS version_hash,
                       TRY_TO_DATE(payload:study:protocolSection:statusModule:lastUpdatePostDateStruct:date::VARCHAR) AS lupd,
                       TRY_TO_DATE(payload:study:protocolSection:statusModule:studyFirstPostDateStruct:date::VARCHAR) AS fpd,
                       payload:study AS study,
                       src_file, src_row
                FROM {db}.RAW.LANDING_BUFFER
                WHERE run_id = ?
                QUALIFY ROW_NUMBER() OVER (
                    PARTITION BY payload:nct_id::VARCHAR
                    ORDER BY lupd DESC NULLS LAST, src_file DESC, src_row DESC) = 1
            )
            SELECT b.nct_id, b.version_hash, b.lupd, b.fpd, FALSE, b.study, ?, b.src_file,
                   CURRENT_TIMESTAMP()::TIMESTAMP_NTZ
            FROM b
            LEFT JOIN {db}.RAW.STUDY_CURRENT c ON c.nct_id = b.nct_id
            WHERE c.nct_id IS NULL OR c.version_hash <> b.version_hash OR c.is_deleted
            """,
            params=[run_id, run_id],
        ).collect()
        new_versions = merge_current(session, db, run_id)
        merge_aliases(session, db, run_id)
        session.sql("COMMIT").collect()
    except Exception:
        session.sql("ROLLBACK").collect()
        raise

    session.sql(f"DELETE FROM {db}.RAW.LANDING_BUFFER WHERE run_id = ?", params=[run_id]).collect()
    return {"rows_fetched": int(fetched), "rows_new_versions": int(new_versions)}


def merge_current(session, db: str, run_id: str) -> int:
    """Upsert STUDY_CURRENT from the versions this run inserted. Returns that count."""
    n = session.sql(
        f"SELECT COUNT(*) FROM {db}.RAW.STUDY_VERSIONS WHERE run_id = ?", params=[run_id]
    ).collect()[0][0]
    session.sql(
        f"""
        MERGE INTO {db}.RAW.STUDY_CURRENT c
        USING (
            SELECT * FROM {db}.RAW.STUDY_VERSIONS WHERE run_id = ?
            QUALIFY ROW_NUMBER() OVER (PARTITION BY nct_id ORDER BY loaded_at DESC) = 1
        ) v
        ON c.nct_id = v.nct_id
        WHEN MATCHED THEN UPDATE SET
            version_hash = v.version_hash, last_update_post_date = v.last_update_post_date,
            first_post_date = v.first_post_date, is_deleted = v.is_deleted, payload = v.payload,
            run_id = v.run_id, loaded_at = v.loaded_at
        WHEN NOT MATCHED THEN INSERT
            (nct_id, version_hash, last_update_post_date, first_post_date, is_deleted, payload, run_id, loaded_at)
            VALUES (v.nct_id, v.version_hash, v.last_update_post_date, v.first_post_date, v.is_deleted,
                    v.payload, v.run_id, v.loaded_at)
        """,
        params=[run_id],
    ).collect()
    return int(n)


def merge_aliases(session, db: str, run_id: str) -> None:
    session.sql(
        f"""
        MERGE INTO {db}.RAW.NCT_ALIASES a
        USING (
            SELECT DISTINCT f.value::VARCHAR AS alias_nct_id, v.nct_id
            FROM {db}.RAW.STUDY_VERSIONS v,
                 LATERAL FLATTEN(input => v.payload:protocolSection:identificationModule:nctIdAliases) f
            WHERE v.run_id = ?
        ) s
        ON a.alias_nct_id = s.alias_nct_id AND a.nct_id = s.nct_id
        WHEN MATCHED THEN UPDATE SET last_seen_at = CURRENT_TIMESTAMP()::TIMESTAMP_NTZ
        WHEN NOT MATCHED THEN INSERT (alias_nct_id, nct_id, first_seen_at, last_seen_at)
            VALUES (s.alias_nct_id, s.nct_id, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ)
        """,
        params=[run_id],
    ).collect()
