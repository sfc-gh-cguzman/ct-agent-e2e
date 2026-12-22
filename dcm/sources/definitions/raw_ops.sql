-- RAW landing + OPS control-plane tables (not dbt-managed).

-- COPY target for one ingest run. Truncated at the start of every run.
DEFINE TABLE {{db}}.RAW.LANDING_BUFFER (
    run_id       VARCHAR NOT NULL,
    src_file     VARCHAR NOT NULL,
    src_row      NUMBER NOT NULL,
    payload      VARIANT,
    loaded_at    TIMESTAMP_NTZ NOT NULL
)
COMMENT = 'Transient COPY target for the current ingest run';

-- Append-only history of every distinct version of every study.
-- version_hash = SHA2 of the payload with volatile fields removed
-- (derivedSection.miscInfoModule.versionHolder is the API snapshot date and changes
-- on every record every day). Tombstones: is_deleted = TRUE, payload NULL.
DEFINE TABLE {{db}}.RAW.STUDY_VERSIONS (
    nct_id                 VARCHAR(11) NOT NULL,
    version_hash           VARCHAR(64) NOT NULL,
    last_update_post_date  DATE,
    first_post_date        DATE,
    is_deleted             BOOLEAN NOT NULL,
    payload                VARIANT,
    run_id                 VARCHAR NOT NULL,
    src_file               VARCHAR,
    loaded_at              TIMESTAMP_NTZ NOT NULL
)
COMMENT = 'Append-only version history (hash-deduped) incl. tombstones. Source of truth for replays and SCD2.';

-- Latest version per study.
DEFINE TABLE {{db}}.RAW.STUDY_CURRENT (
    nct_id                 VARCHAR(11) NOT NULL,
    version_hash           VARCHAR(64) NOT NULL,
    last_update_post_date  DATE,
    first_post_date        DATE,
    is_deleted             BOOLEAN NOT NULL,
    payload                VARIANT,
    run_id                 VARCHAR NOT NULL,
    loaded_at              TIMESTAMP_NTZ NOT NULL
)
COMMENT = 'Current version per NCT ID (incl. tombstoned studies)';

DEFINE TABLE {{db}}.RAW.NCT_ALIASES (
    alias_nct_id   VARCHAR(11) NOT NULL,
    nct_id         VARCHAR(11) NOT NULL,
    first_seen_at  TIMESTAMP_NTZ NOT NULL,
    last_seen_at   TIMESTAMP_NTZ NOT NULL
)
COMMENT = 'Obsolete/duplicate NCT IDs redirected to a published NCT (identificationModule.nctIdAliases)';

-- -------------------------------- OPS ---------------------------------------

DEFINE TABLE {{db}}.OPS.INGEST_WATERMARK (
    source                      VARCHAR NOT NULL,
    last_update_post_date       DATE,
    api_data_timestamp          TIMESTAMP_NTZ,
    run_id                      VARCHAR,
    updated_at                  TIMESTAMP_NTZ
)
COMMENT = 'High-water marks for API ingestion. source = ctgov_studies';

DEFINE TABLE {{db}}.OPS.TRANSFORM_WATERMARK (
    pipeline            VARCHAR NOT NULL,
    published_through   TIMESTAMP_NTZ NOT NULL,
    run_id              VARCHAR,
    updated_at          TIMESTAMP_NTZ
)
COMMENT = 'RAW.STUDY_VERSIONS.loaded_at published to SILVER/GOLD. Advances only inside OPS.PUBLISH_CHANGESET.';

DEFINE TABLE {{db}}.OPS.RUN_LOG (
    run_id              VARCHAR NOT NULL,
    component           VARCHAR NOT NULL,
    mode                VARCHAR,
    status              VARCHAR NOT NULL,
    started_at          TIMESTAMP_NTZ NOT NULL,
    ended_at            TIMESTAMP_NTZ,
    api_data_timestamp  TIMESTAMP_NTZ,
    api_count_total     NUMBER,
    pages               NUMBER,
    rows_fetched        NUMBER,
    rows_new_versions   NUMBER,
    details             VARIANT
)
COMMENT = 'One row per component execution (ingest, publish, finalizer, reconcile)';

DEFINE TABLE {{db}}.OPS.API_SCHEMA_SNAPSHOTS (
    snapshot_hash   VARCHAR(64) NOT NULL,
    captured_at     TIMESTAMP_NTZ NOT NULL,
    field_count     NUMBER NOT NULL,
    fields          VARIANT NOT NULL,
    run_id          VARCHAR
)
COMMENT = 'Flattened /api/v2/studies/metadata. New row only when the hash changes.';

DEFINE TABLE {{db}}.OPS.EVAL_RESULTS (
    eval_name     VARCHAR NOT NULL,
    git_sha       VARCHAR,
    environment   VARCHAR,
    metric        VARCHAR NOT NULL,
    value         FLOAT,
    details       VARIANT,
    evaluated_at  TIMESTAMP_NTZ NOT NULL
)
COMMENT = 'AI eval results (semantic view VQR pass rate, search recall@10). Baselines for CI gates.';

DEFINE TABLE {{db}}.OPS.PUBLISH_LOG (
    run_id         VARCHAR NOT NULL,
    mode           VARCHAR NOT NULL,
    prod_table     VARCHAR NOT NULL,
    strategy       VARCHAR NOT NULL,
    rows_deleted   NUMBER,
    rows_inserted  NUMBER,
    rows_merged    NUMBER,
    published_at   TIMESTAMP_NTZ NOT NULL
)
COMMENT = 'Per-table row counts for every publish transaction';
