-- Daily pipeline task graph. One serial graph so ingest and publish never overlap (the
-- watermark changeset relies on it).
--
--   T_ROOT       (cron)  Saturday: reconcile first. Always: incremental ingest (version-gated).
--                        Return value '<run_id>|<pending_versions>'.
--   T_DBT_BUILD          dbt build (mode=incremental) only if there is unpublished work.
--   T_PUBLISH            OPS.PUBLISH_CHANGESET (audit gate + atomic publish). Fails the task on
--                        AUDIT_FAILED so the finalizer alerts and the next run retries.
--   T_FINALIZER          Always runs. Logs the graph outcome; emails on any failure.
--
-- Pausing: tasks are declared STARTED, and DCM re-asserts that on every deploy. To pause,
-- change STARTED -> SUSPENDED on T_ROOT and deploy (ALTER TASK ... SUSPEND is undone by
-- the next deploy).

DEFINE TASK {{db}}.OPS.T_ROOT
    WAREHOUSE = '{{ingest_wh}}'
    SCHEDULE = '{{daily_cron}}'
    USER_TASK_TIMEOUT_MS = 7200000
    COMMENT = 'CT.gov daily root: weekly reconcile (Sat) + incremental ingest'
    STARTED
AS
DECLARE
    rid VARCHAR;
    rv_out VARCHAR;
    pending_versions INTEGER;
BEGIN
    rid := 'daily-' || TO_VARCHAR(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP()), 'YYYYMMDD"T"HH24MISS');
    IF (DAYOFWEEKISO(CONVERT_TIMEZONE('UTC', CURRENT_TIMESTAMP())) = 6) THEN
        EXECUTE IMMEDIATE 'EXECUTE CODE BUNDLE {{db}}.OPS.CTG_INGEST ENTRYPOINT = ''main.py'' '
            || 'ARGUMENTS = (''--mode'', ''reconcile'', ''--run-id'', ''' || rid || '-reconcile'')';
    END IF;
    EXECUTE IMMEDIATE 'EXECUTE CODE BUNDLE {{db}}.OPS.CTG_INGEST ENTRYPOINT = ''main.py'' '
        || 'ARGUMENTS = (''--mode'', ''incremental'', ''--run-id'', ''' || rid || ''')';

    SELECT COUNT(*) INTO :pending_versions
      FROM {{db}}.RAW.STUDY_VERSIONS
     WHERE loaded_at > (SELECT COALESCE(MAX(published_through), '1900-01-01'::TIMESTAMP_NTZ)
                          FROM {{db}}.OPS.TRANSFORM_WATERMARK WHERE pipeline = 'ctg');
    rv_out := :rid || '|' || :pending_versions;
    CALL SYSTEM$SET_RETURN_VALUE(:rv_out);
END;

DEFINE TASK {{db}}.OPS.T_DBT_BUILD
    WAREHOUSE = '{{transform_wh}}'
    USER_TASK_TIMEOUT_MS = 10800000
    COMMENT = 'dbt build of the changeset into SILVER_STAGE/GOLD_STAGE (+ tests, audit gate view)'
    AFTER {{db}}.OPS.T_ROOT
    STARTED
AS
DECLARE
    rv VARCHAR;
    rid VARCHAR;
    rv_out VARCHAR;
BEGIN
    rv := SYSTEM$GET_PREDECESSOR_RETURN_VALUE('T_ROOT');
    rid := SPLIT_PART(:rv, '|', 1);
    IF (SPLIT_PART(:rv, '|', 2)::INTEGER = 0) THEN
        rv_out := :rid || '|nothing_to_do';
        CALL SYSTEM$SET_RETURN_VALUE(:rv_out);
        RETURN 'nothing_to_do';
    END IF;
    EXECUTE IMMEDIATE 'EXECUTE DBT PROJECT {{db}}.OPS.CTG_DBT '
        || 'ENV_VARS = (''DBT_DATABASE'' = ''{{db}}'', ''DBT_WAREHOUSE'' = ''{{transform_wh}}'') '
        || 'ARGS = ''build --vars "{mode: incremental, run_id: ' || :rid || '}"''';
    rv_out := :rid || '|built';
    CALL SYSTEM$SET_RETURN_VALUE(:rv_out);
END;

DEFINE TASK {{db}}.OPS.T_PUBLISH
    WAREHOUSE = '{{transform_wh}}'
    USER_TASK_TIMEOUT_MS = 3600000
    COMMENT = 'Write-audit-publish: audit gate then atomic publish + watermark advance'
    AFTER {{db}}.OPS.T_DBT_BUILD
    STARTED
AS
DECLARE
    rv VARCHAR;
    rid VARCHAR;
    rv_out VARCHAR;
    res VARIANT;
    audit_failed EXCEPTION (-20002, 'CTG audit gate blocked publish: see OPS.RUN_LOG (component=publish)');
BEGIN
    rv := SYSTEM$GET_PREDECESSOR_RETURN_VALUE('T_DBT_BUILD');
    rid := SPLIT_PART(:rv, '|', 1);
    IF (SPLIT_PART(:rv, '|', 2) <> 'built') THEN
        rv_out := :rid || '|skipped';
        CALL SYSTEM$SET_RETURN_VALUE(:rv_out);
        RETURN 'skipped';
    END IF;
    CALL {{db}}.OPS.PUBLISH_CHANGESET(:rid, 'incremental') INTO :res;
    rv_out := :rid || '|' || res:status::VARCHAR;
    CALL SYSTEM$SET_RETURN_VALUE(:rv_out);
    IF (res:status::VARCHAR = 'AUDIT_FAILED') THEN
        RAISE audit_failed;
    END IF;
END;

DEFINE TASK {{db}}.OPS.T_FINALIZER
    WAREHOUSE = '{{transform_wh}}'
    COMMENT = 'Always runs after the graph: logs outcome, emails on failure'
    FINALIZE = {{db}}.OPS.T_ROOT
    STARTED
AS
DECLARE
    gid VARCHAR;
    n_failed INTEGER;
    msg VARCHAR;
BEGIN
    gid := SYSTEM$TASK_RUNTIME_INFO('CURRENT_TASK_GRAPH_RUN_GROUP_ID');
    SELECT COUNT_IF(state IN ('FAILED', 'CANCELLED')),
           LISTAGG(IFF(state IN ('FAILED', 'CANCELLED'), name || ' ' || state || ': ' || LEFT(COALESCE(error_message, ''), 500), NULL), '\n')
      INTO :n_failed, :msg
      FROM TABLE({{db}}.INFORMATION_SCHEMA.TASK_HISTORY(
                SCHEDULED_TIME_RANGE_START => DATEADD('day', -2, CURRENT_TIMESTAMP()), RESULT_LIMIT => 10000))
     WHERE graph_run_group_id = :gid AND database_name = '{{db}}' AND name <> 'T_FINALIZER';
    INSERT INTO {{db}}.OPS.RUN_LOG (run_id, component, mode, status, started_at, ended_at, details)
        SELECT :gid, 'finalizer', 'daily', IFF(:n_failed > 0, 'FAILED', 'SUCCEEDED'),
               CURRENT_TIMESTAMP()::TIMESTAMP_NTZ, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ,
               OBJECT_CONSTRUCT('failed_tasks', :n_failed, 'errors', :msg);
{%- if alerts %}
    IF (n_failed > 0) THEN
        CALL SYSTEM$SEND_EMAIL('{{email_integration}}', '{{alert_recipient}}',
            '[CTG {{db}}] daily pipeline FAILED (' || :n_failed || ' task(s))',
            :msg || '\n\nTask graph run: ' || :gid || '\nRunbook: docs/RUNBOOK.md');
    END IF;
{%- endif %}
END;
