"""CTG_INGEST entrypoint.

Modes
  incremental       Version gate, then LastUpdatePostDate >= watermark - overlap. Daily.
  backfill          One StudyFirstPostDate partition (--start/--end). Does not touch the watermark.
  seed-watermark    After backfill: watermark := MAX(last_update_post_date) in RAW.STUDY_CURRENT.
  reconcile         Weekly: tombstone vanished studies, re-land missing ones, prune landing files.
  schema-snapshot   Snapshot /studies/metadata + /studies/enums (also runs inside incremental).
  ids               Re-land specific NCT IDs (--ids NCT1,NCT2). Repair tool.

Runs unchanged locally (SNOWFLAKE_CONNECTION_NAME=<conn> python main.py ...) and as a Code
Bundle (session injected by the runtime).
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import uuid
from datetime import UTC, date, datetime, timedelta

from ctgov import landing, reconcile, schema_snapshot, watermark
from ctgov.client import CtgovClient, first_post_filter, last_update_filter

log = logging.getLogger("ctg_ingest")


def get_session():
    from snowflake.snowpark import Session

    try:
        from snowflake.snowpark.context import get_active_session

        return get_active_session()
    except Exception:
        conn = os.environ.get("SNOWFLAKE_CONNECTION_NAME")
        cfg = {"connection_name": conn} if conn else {}
        return Session.builder.configs(cfg).getOrCreate()


def parse_args(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--mode", required=True,
                   choices=["incremental", "backfill", "seed-watermark", "reconcile", "schema-snapshot", "ids"])
    p.add_argument("--db", default=os.environ.get("CTG_DB", "CTG_PROD"))
    p.add_argument("--run-id", default=None)
    p.add_argument("--overlap-days", type=int, default=int(os.environ.get("CTG_OVERLAP_DAYS", "3")))
    p.add_argument("--page-size", type=int, default=1000)
    p.add_argument("--start", help="backfill: StudyFirstPostDate range start (YYYY-MM-DD or MIN)")
    p.add_argument("--end", help="backfill: StudyFirstPostDate range end (YYYY-MM-DD or MAX)")
    p.add_argument("--since", help="incremental: override watermark start date (YYYY-MM-DD)")
    p.add_argument("--ids", help="ids: comma-separated NCT IDs")
    p.add_argument("--force", action="store_true", help="incremental: ignore the version gate")
    return p.parse_args(argv)


def _now(session):
    """RUN_LOG timestamps use the Snowflake session clock (CURRENT_TIMESTAMP()::TIMESTAMP_NTZ),
    the same convention as every SQL writer in the pipeline, so lag math in OPS views is consistent."""
    return session.sql("SELECT CURRENT_TIMESTAMP()::TIMESTAMP_NTZ").collect()[0][0]


def run(args, session, client: CtgovClient) -> dict:
    db = landing.safe(args.db, "db")
    run_id = landing.safe(args.run_id or f"{args.mode}-{datetime.now(UTC):%Y%m%dT%H%M%S}-{uuid.uuid4().hex[:8]}", "run_id")
    session.query_tag = json.dumps({"app": "ctg", "layer": "ingest", "mode": args.mode, "run_id": run_id})
    # Code Bundle sessions start without a current database; Snowpark helpers (save_as_table
    # temp objects) issue unqualified DDL.
    session.use_database(db)
    session.use_schema("OPS")
    started = _now(session)
    row = {"run_id": run_id, "component": "ingest", "mode": args.mode, "started_at": started}

    try:
        result = _dispatch(args, session, client, db, run_id)
        row.update(status=result.pop("status", "SUCCEEDED"), **{k: result.pop(k) for k in list(result)
                   if k in ("api_data_timestamp", "api_count_total", "pages", "rows_fetched", "rows_new_versions")})
        row["details"] = {**result, "http_requests": client.requests_made, "http_retries": client.retries}
    except Exception as e:
        row.update(status="FAILED", details={"error": f"{type(e).__name__}: {e}",
                                             "http_requests": client.requests_made, "http_retries": client.retries})
        row["ended_at"] = _now(session)
        watermark.log_run(session, db, row)
        raise
    row["ended_at"] = _now(session)
    watermark.log_run(session, db, row)
    return row


def _dispatch(args, session, client, db, run_id) -> dict:
    if args.mode == "schema-snapshot":
        return schema_snapshot.snapshot(session, client, db, run_id)
    if args.mode == "seed-watermark":
        return _seed_watermark(session, client, db, run_id)
    if args.mode == "reconcile":
        return reconcile.reconcile(session, client, db, run_id)
    if args.mode == "ids":
        ids = [landing.safe(i.strip(), "nct_id") for i in (args.ids or "").split(",") if i.strip()]
        return _land(session, client, db, run_id, "ids", dict(ids=ids, page_size=200))
    if args.mode == "backfill":
        if not (args.start and args.end):
            raise ValueError("backfill requires --start and --end")
        part = f"{args.start}_{args.end}"
        return _land(session, client, db, run_id, "backfill",
                     dict(filter_advanced=first_post_filter(args.start, args.end), page_size=args.page_size),
                     partition=part)
    return _incremental(args, session, client, db, run_id)


def _incremental(args, session, client, db, run_id) -> dict:
    version = client.version()
    api_ts = datetime.fromisoformat(version["dataTimestamp"])
    wm = watermark.read_watermark(session, db)
    if wm is None:
        raise RuntimeError("no ingest watermark: run backfill partitions, then --mode seed-watermark")
    if not args.force and not args.since and wm["api_data_timestamp"] and api_ts <= wm["api_data_timestamp"]:
        log.info("API dataTimestamp %s not newer than %s; skipping", api_ts, wm["api_data_timestamp"])
        return {"status": "SKIPPED", "api_data_timestamp": api_ts, "reason": "api_not_refreshed"}

    since = date.fromisoformat(args.since) if args.since else wm["last_update_post_date"] - timedelta(days=args.overlap_days)
    result = _land(session, client, db, run_id, "incremental",
                   dict(filter_advanced=last_update_filter(since.isoformat()), page_size=args.page_size))
    max_lupd = session.sql(
        f"SELECT MAX(last_update_post_date) FROM {db}.RAW.STUDY_CURRENT WHERE NOT is_deleted"
    ).collect()[0][0]
    watermark.advance_watermark(session, db, run_id, max_lupd, api_ts)
    snap = schema_snapshot.snapshot(session, client, db, run_id)
    return {**result, "api_data_timestamp": api_ts, "since": since.isoformat(), "schema": snap}


def _land(session, client, db, run_id, mode, page_kwargs, partition=None) -> dict:
    prefix = landing.stage_prefix(db, mode, run_id, partition)
    pages = 0
    total = None
    for page in client.iter_study_pages(**page_kwargs):
        if page.total_count is not None:
            total = page.total_count
        if not page.studies:
            continue
        pages += 1
        landing.put_page(session, prefix, pages, page.studies)
        if pages % 25 == 0:
            log.info("%s: %s pages landed (%s of %s studies)", run_id, pages, pages * page_kwargs["page_size"], total)
    counts = landing.load_run(session, db, run_id, prefix) if pages else {"rows_fetched": 0, "rows_new_versions": 0}
    if total is not None and counts["rows_fetched"] < total:
        # The API set can grow while paging; it should never shrink below countTotal.
        raise RuntimeError(f"fetched {counts['rows_fetched']} < countTotal {total}; refusing partial load")
    return {"api_count_total": total, "pages": pages, "stage_prefix": prefix, **counts}


def _seed_watermark(session, client, db, run_id) -> dict:
    max_lupd, n = session.sql(
        f"SELECT MAX(last_update_post_date), COUNT(*) FROM {db}.RAW.STUDY_CURRENT WHERE NOT is_deleted"
    ).collect()[0]
    if not n:
        raise RuntimeError("RAW.STUDY_CURRENT is empty; run backfill first")
    # api_data_timestamp left NULL so the first incremental is not gated.
    watermark.advance_watermark(session, db, run_id, max_lupd, None)
    return {"seeded_last_update_post_date": str(max_lupd), "studies": int(n)}


def main(argv=None) -> dict:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s", stream=sys.stdout)
    args = parse_args(argv)
    session = get_session()
    row = run(args, session, CtgovClient())
    print(json.dumps(row, default=str))
    return row


# No sys.exit(): the Code Bundle runner (runpy) reports SystemExit - even exit code 0 - as a
# failed execution. Success = return normally; failure = an uncaught exception.
if __name__ == "__main__":
    main()
