{% if alerts %}
-- Alerts (warehouse-backed: the budget covers the warehouse via its COST_CENTER tag).
-- All email {{alert_recipient}} through {{email_integration}}.

-- Freshness SLO: no successful publish for >= {{slo_max_lag_hours}}h. Checked hourly; to avoid
-- paging every hour it fires on the first breached hour and then once per day.
DEFINE ALERT {{db}}.OPS.ALERT_FRESHNESS_SLO
    WAREHOUSE = {{transform_wh}}
    SCHEDULE = '{{slo_cron}}'
    STARTED
    IF (EXISTS (
        SELECT 1 FROM {{db}}.OPS.V_PIPELINE_HEALTH
        WHERE hours_since_publish >= {{slo_max_lag_hours}}
          AND MOD(hours_since_publish - {{slo_max_lag_hours}}, 24) = 0
    ))
    THEN
        CALL SYSTEM$SEND_EMAIL('{{email_integration}}', '{{alert_recipient}}',
            '[CTG {{db}}] freshness SLO breached (>= {{slo_max_lag_hours}}h since last publish)',
            'No successful publish in the last {{slo_max_lag_hours}} hours. Check SELECT * FROM {{db}}.OPS.V_PIPELINE_HEALTH and docs/RUNBOOK.md.');

-- DMF expectation violated on a published table in the last hour.
DEFINE ALERT {{db}}.OPS.ALERT_DQ_EXPECTATIONS
    WAREHOUSE = {{transform_wh}}
    SCHEDULE = '{{slo_cron}}'
    STARTED
    IF (EXISTS (
        SELECT 1 FROM {{db}}.OPS.V_DQ_EXPECTATIONS
        WHERE expectation_violated
          AND measurement_time > DATEADD('hour', -1, CURRENT_TIMESTAMP())
    ))
    THEN
        CALL SYSTEM$SEND_EMAIL('{{email_integration}}', '{{alert_recipient}}',
            '[CTG {{db}}] data quality expectation violated',
            'One or more DMF expectations failed. SELECT * FROM {{db}}.OPS.V_DQ_EXPECTATIONS WHERE expectation_violated;');

-- The CT.gov API schema changed (new snapshot captured by the ingest bundle in the last day).
-- Breaking changes in consumed modules already fail the dbt build; this is the heads-up for
-- additions worth modeling.
DEFINE ALERT {{db}}.OPS.ALERT_API_SCHEMA_CHANGED
    WAREHOUSE = {{transform_wh}}
    SCHEDULE = 'USING CRON 0 18 * * * UTC'
    STARTED
    IF (EXISTS (
        SELECT 1 FROM {{db}}.OPS.API_SCHEMA_SNAPSHOTS
        WHERE captured_at > DATEADD('day', -1, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ)
          AND (SELECT COUNT(*) FROM {{db}}.OPS.API_SCHEMA_SNAPSHOTS) > 1
    ))
    THEN
        CALL SYSTEM$SEND_EMAIL('{{email_integration}}', '{{alert_recipient}}',
            '[CTG {{db}}] ClinicalTrials.gov API schema changed',
            'A new API schema snapshot was captured. Review: SELECT * FROM {{db}}.OPS.API_SCHEMA_DRIFT;');
{% endif %}
