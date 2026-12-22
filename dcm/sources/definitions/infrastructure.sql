-- Databases, schemas, warehouses, stages, file formats, governance tags.

{% if manage_database %}
DEFINE DATABASE {{db}}
    COMMENT = 'ClinicalTrials.gov v2 pipeline (RAW -> SILVER -> GOLD)';
{% endif %}

DEFINE SCHEMA {{db}}.RAW
    COMMENT = 'Immutable landing: every distinct version of every study as VARIANT. Engineer-only.'
    DATA_RETENTION_TIME_IN_DAYS = {{retention_days}};

DEFINE SCHEMA {{db}}.SILVER
    COMMENT = 'Normalized relational core. AACT-compatible table and column names, plus SCD2 history.'
    DATA_RETENTION_TIME_IN_DAYS = {{retention_days}};

DEFINE SCHEMA {{db}}.GOLD
    COMMENT = 'AI-shaped consumption layer: star schema, search corpus, semantic view.'
    DATA_RETENTION_TIME_IN_DAYS = {{retention_days}};

DEFINE SCHEMA {{db}}.SHARE
    COMMENT = 'Consumer contract for the Marketplace listing (CKE): secure views, semantic view, Cortex Search. The only schema granted to the share.'
    DATA_RETENTION_TIME_IN_DAYS = {{retention_days}};

DEFINE SCHEMA {{db}}.SILVER_STAGE
    COMMENT = 'Per-run changeset slices built by dbt; audited before publish. Do not query.'
    DATA_RETENTION_TIME_IN_DAYS = 1;

DEFINE SCHEMA {{db}}.GOLD_STAGE
    COMMENT = 'Per-run changeset slices built by dbt; audited before publish. Do not query.'
    DATA_RETENTION_TIME_IN_DAYS = 1;

DEFINE SCHEMA {{db}}.OPS
    COMMENT = 'Pipeline control plane: watermarks, run log, schema snapshots, publish manifest, cache, SLOs, cost.'
    DATA_RETENTION_TIME_IN_DAYS = {{retention_days}};

{% if manage_warehouses %}
DEFINE WAREHOUSE {{ingest_wh}}
WITH
    WAREHOUSE_SIZE = '{{ingest_wh_size}}'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'CT.gov ingest: Code Bundle API pulls + COPY. Network-bound.';

DEFINE WAREHOUSE {{transform_wh}}
WITH
    WAREHOUSE_SIZE = '{{transform_wh_size}}'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'CT.gov transforms: dbt build, publish, DMFs, alerts.';
{% endif %}

-- Landing zone for NDJSON.gz pages written by the ingest bundle.
DEFINE STAGE {{db}}.RAW.LANDING
    DIRECTORY = (ENABLE = TRUE)
    ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
    COMMENT = 'NDJSON.gz study pages: <mode>/dt=<date>/run=<run_id>/part-NNNNN.json.gz';

-- Source for CREATE CODE BUNDLE (uploaded by scripts/deploy_bundle.sh).
DEFINE STAGE {{db}}.OPS.CODE
    DIRECTORY = (ENABLE = TRUE)
    ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
    COMMENT = 'Code Bundle sources, one prefix per bundle version';

DEFINE FILE FORMAT {{db}}.RAW.NDJSON_GZ
    TYPE = 'JSON'
    COMPRESSION = 'GZIP'
    STRIP_OUTER_ARRAY = FALSE
    COMMENT = 'One study JSON object per line';

-- Cost attribution tags.
DEFINE TAG {{db}}.OPS.COST_CENTER
    ALLOWED_VALUES 'clinical_trials'
    COMMENT = 'Cost center for chargeback';

DEFINE TAG {{db}}.OPS.PIPELINE_LAYER
    ALLOWED_VALUES 'ingest', 'transform'
    COMMENT = 'Pipeline layer for cost attribution';

-- Shared database (manage_database = false): tag the pipeline schemas, not the database, so
-- the budget covers only what this project owns.
-- Pre-existing warehouses (manage_warehouses = false) are not ours to tag.
ATTACH TAG {{db}}.OPS.COST_CENTER = 'clinical_trials'
    TO
{% if manage_warehouses %}
       WAREHOUSE {{ingest_wh}},
       WAREHOUSE {{transform_wh}},
{% endif %}
{% if manage_database %}
       DATABASE {{db}};
{% else %}
       SCHEMA {{db}}.RAW,
       SCHEMA {{db}}.SILVER,
       SCHEMA {{db}}.GOLD,
       SCHEMA {{db}}.SHARE,
       SCHEMA {{db}}.SILVER_STAGE,
       SCHEMA {{db}}.GOLD_STAGE,
       SCHEMA {{db}}.OPS;
{% endif %}

{% if manage_warehouses %}
ATTACH TAG {{db}}.OPS.PIPELINE_LAYER = 'ingest' TO WAREHOUSE {{ingest_wh}};
ATTACH TAG {{db}}.OPS.PIPELINE_LAYER = 'transform' TO WAREHOUSE {{transform_wh}};
{% endif %}
