-- One-off historical backfill: 11 StudyFirstPostDate partitions (47k-74k studies each,
-- verified to sum to /stats/size.totalStudies) run as parallel children of a task graph.
-- Not part of DCM - it runs once (or for a disaster rebuild) and is dropped afterwards.
--
--   snow sql -c <conn> -f scripts/backfill.sql <vars>     (snow -D templating, no Jinja)
--   PROD: -D db=CTG_PROD -D role=CTG_PIPELINE_ADMIN -D ingest_wh=CTG_INGEST_WH -D transform_wh=CTG_TRANSFORM_WH
--   -- wait for completion (see the monitoring query at the bottom), then:
--   snow sql -c <conn> -f scripts/backfill_cleanup.sql -D db=... -D role=...
--
-- Each partition is idempotent (hash-dedup load), so re-running a failed child is safe.

USE ROLE <% role %>;
USE WAREHOUSE <% transform_wh %>;
-- Children run on the SMALL transform warehouse: 11 concurrent Python sandboxes plus
-- 11 large COPY/INSERTs would queue on the XS ingest warehouse.

CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_ROOT
  WAREHOUSE = <% ingest_wh %>
  COMMENT = 'One-off backfill root (manual EXECUTE TASK)'
AS
  SELECT 'backfill started';

CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P01 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', 'MIN', '--end', '2007-12-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P02 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2008-01-01', '--end', '2010-12-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P03 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2011-01-01', '--end', '2013-12-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P04 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2014-01-01', '--end', '2015-12-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P05 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2016-01-01', '--end', '2017-12-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P06 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2018-01-01', '--end', '2019-06-30');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P07 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2019-07-01', '--end', '2020-12-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P08 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2021-01-01', '--end', '2022-06-30');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P09 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2022-07-01', '--end', '2023-12-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P10 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2024-01-01', '--end', '2025-03-31');
CREATE OR REPLACE TASK <% db %>.OPS.T_BACKFILL_P11 WAREHOUSE = <% transform_wh %> USER_TASK_TIMEOUT_MS = 10800000 AFTER <% db %>.OPS.T_BACKFILL_ROOT
AS EXECUTE CODE BUNDLE <% db %>.OPS.CTG_INGEST ENTRYPOINT = 'main.py' ARGUMENTS = ('--mode', 'backfill', '--start', '2025-04-01', '--end', 'MAX');

-- Resume the children (the unscheduled root can't be resumed - and doesn't need to be),
-- then fire the root once.
ALTER TASK <% db %>.OPS.T_BACKFILL_P01 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P02 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P03 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P04 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P05 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P06 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P07 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P08 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P09 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P10 RESUME;
ALTER TASK <% db %>.OPS.T_BACKFILL_P11 RESUME;
EXECUTE TASK <% db %>.OPS.T_BACKFILL_ROOT;

-- Monitor:
-- SELECT run_id, status, rows_fetched, rows_new_versions, DATEDIFF('s', started_at, ended_at) secs,
--        details:http_retries, details:error
-- FROM <% db %>.OPS.RUN_LOG WHERE mode = 'backfill' ORDER BY started_at;
