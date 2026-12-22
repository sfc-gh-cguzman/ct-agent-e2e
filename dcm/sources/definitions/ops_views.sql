-- Operational views: health, SLOs, cost. Read by alerts.sql, the runbook, and humans.
-- *_at NTZ columns are written with CURRENT_TIMESTAMP()::TIMESTAMP_NTZ (account timezone).

DEFINE VIEW {{db}}.OPS.V_PIPELINE_HEALTH
COMMENT = 'One row: latest ingest/publish/finalizer outcomes, API freshness, publish lag, pending work'
AS
WITH last_runs AS (
    SELECT component, status, started_at, ended_at, run_id, details,
           ROW_NUMBER() OVER (PARTITION BY component ORDER BY started_at DESC) AS rn
    FROM {{db}}.OPS.RUN_LOG
    WHERE component IN ('ingest', 'publish', 'finalizer') AND COALESCE(mode, '') NOT IN ('backfill', 'schema-snapshot')
)
SELECT
    (SELECT status FROM last_runs WHERE component = 'ingest' AND rn = 1)          AS last_ingest_status,
    (SELECT ended_at FROM last_runs WHERE component = 'ingest' AND rn = 1)        AS last_ingest_at,
    (SELECT status FROM last_runs WHERE component = 'publish' AND rn = 1)         AS last_publish_status,
    (SELECT ended_at FROM last_runs WHERE component = 'publish' AND rn = 1)       AS last_publish_at,
    (SELECT status FROM last_runs WHERE component = 'finalizer' AND rn = 1)       AS last_graph_status,
    (SELECT MAX(ended_at) FROM {{db}}.OPS.RUN_LOG WHERE component = 'publish' AND status = 'SUCCEEDED') AS last_successful_publish_at,
    DATEDIFF('hour', last_successful_publish_at, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ)                    AS hours_since_publish,
    (SELECT api_data_timestamp FROM {{db}}.OPS.INGEST_WATERMARK WHERE source = 'ctgov_studies')         AS api_data_timestamp,
    (SELECT last_update_post_date FROM {{db}}.OPS.INGEST_WATERMARK WHERE source = 'ctgov_studies')      AS ingest_watermark_date,
    (SELECT published_through FROM {{db}}.OPS.TRANSFORM_WATERMARK WHERE pipeline = 'ctg')              AS published_through,
    (SELECT COUNT(*) FROM {{db}}.RAW.STUDY_VERSIONS
      WHERE loaded_at > (SELECT COALESCE(MAX(published_through), '1900-01-01'::TIMESTAMP_NTZ)
                         FROM {{db}}.OPS.TRANSFORM_WATERMARK WHERE pipeline = 'ctg'))                    AS unpublished_versions,
    (SELECT COUNT(*) FROM {{db}}.RAW.STUDY_CURRENT WHERE NOT is_deleted)                               AS active_studies,
    (SELECT COUNT(*) FROM {{db}}.RAW.STUDY_CURRENT WHERE is_deleted)                                   AS tombstoned_studies;

DEFINE VIEW {{db}}.OPS.V_RUN_HISTORY
COMMENT = 'Daily runs: ingest volume, new versions, publish result, duration'
AS
SELECT i.run_id, i.started_at, i.status AS ingest_status, i.api_count_total, i.rows_fetched, i.rows_new_versions,
       DATEDIFF('second', i.started_at, i.ended_at) AS ingest_seconds,
       p.status AS publish_status, p.rows_new_versions AS published_studies,
       DATEDIFF('second', p.started_at, p.ended_at) AS publish_seconds,
       i.details:http_retries::NUMBER AS http_retries
FROM {{db}}.OPS.RUN_LOG i
LEFT JOIN {{db}}.OPS.RUN_LOG p ON p.run_id = i.run_id AND p.component = 'publish'
WHERE i.component = 'ingest' AND i.mode = 'incremental';

{% if account_usage %}
DEFINE VIEW {{db}}.OPS.V_COST_DAILY
COMMENT = 'Daily credits by pipeline component: warehouses, AI functions, Cortex Search, DMFs, serverless tasks. ACCOUNT_USAGE latency up to ~3h.'
AS
SELECT start_time::DATE AS usage_date, 'warehouse:' || warehouse_name AS component, SUM(credits_used) AS credits
FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY
WHERE warehouse_name IN ('{{ingest_wh}}', '{{transform_wh}}')
GROUP BY 1, 2
UNION ALL
SELECT q.start_time::DATE, 'ai_functions:' || LOWER(c.function_name), SUM(c.token_credits)
FROM SNOWFLAKE.ACCOUNT_USAGE.CORTEX_FUNCTIONS_QUERY_USAGE_HISTORY c
JOIN SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY q ON q.query_id = c.query_id
WHERE q.warehouse_name IN ('{{ingest_wh}}', '{{transform_wh}}')
GROUP BY 1, 2
UNION ALL
SELECT usage_date, 'cortex_search:' || LOWER(consumption_type), SUM(credits)
FROM SNOWFLAKE.ACCOUNT_USAGE.CORTEX_SEARCH_DAILY_USAGE_HISTORY
WHERE database_name = '{{db}}'
GROUP BY 1, 2
UNION ALL
SELECT start_time::DATE, 'data_metric_functions', SUM(credits_used)
FROM SNOWFLAKE.ACCOUNT_USAGE.DATA_QUALITY_MONITORING_USAGE_HISTORY
WHERE database_name = '{{db}}'
GROUP BY 1, 2
UNION ALL
SELECT start_time::DATE, 'serverless_tasks', SUM(credits_used)
FROM SNOWFLAKE.ACCOUNT_USAGE.SERVERLESS_TASK_HISTORY
WHERE database_name = '{{db}}'
GROUP BY 1, 2;

DEFINE VIEW {{db}}.OPS.V_COST_PER_RUN
COMMENT = 'Warehouse compute credits attributed to each pipeline run via query_tag run_id (ingest bundle sets it; dbt layer tagged)'
AS
SELECT TRY_PARSE_JSON(query_tag):run_id::VARCHAR AS run_id,
       COALESCE(TRY_PARSE_JSON(query_tag):layer::VARCHAR, 'untagged') AS layer,
       MIN(start_time) AS first_query_at,
       COUNT(*) AS queries,
       SUM(credits_attributed_compute) AS credits
FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_ATTRIBUTION_HISTORY
WHERE warehouse_name IN ('{{ingest_wh}}', '{{transform_wh}}')
  AND TRY_PARSE_JSON(query_tag):app::VARCHAR = 'ctg'
GROUP BY 1, 2;
{% endif %}

{% if dmfs %}
DEFINE VIEW {{db}}.OPS.V_DQ_EXPECTATIONS
COMMENT = 'Latest DMF expectation status for CTG tables'
AS
SELECT table_schema, table_name, metric_name, expectation_name, expectation_expression, value,
       expectation_violated, measurement_time
FROM SNOWFLAKE.LOCAL.DATA_QUALITY_MONITORING_EXPECTATION_STATUS
WHERE table_database = '{{db}}'
QUALIFY ROW_NUMBER() OVER (PARTITION BY table_schema, table_name, expectation_name ORDER BY measurement_time DESC) = 1;
{% endif %}
