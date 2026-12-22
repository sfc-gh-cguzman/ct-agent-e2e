-- Write-audit-publish: atomically move the audited stage slices into prod.

DEFINE PROCEDURE {{db}}.OPS.PUBLISH_CHANGESET(RUN_ID VARCHAR, MODE VARCHAR)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Publish SILVER_STAGE/GOLD_STAGE slices to SILVER/GOLD per OPS.PUBLISH_MANIFEST in one transaction; advance OPS.TRANSFORM_WATERMARK. Aborts (no changes) if SILVER_STAGE.AUDIT_GATE has a blocking failure.'
EXECUTE AS OWNER
AS
$$
DECLARE
    blocking_failures INTEGER;
    failed_checks VARCHAR;
    cs_rows INTEGER;
    new_wm TIMESTAMP_NTZ;
    started TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()::TIMESTAMP_NTZ;
    stage_rel VARCHAR;
    prod_rel VARCHAR;
    col_list VARCHAR;
    set_list VARCHAR;
    src_list VARCHAR;
    diff_cond VARCHAR;
    stmt VARCHAR;
    n_del INTEGER;
    n_ins INTEGER;
    n_merge INTEGER;
    tables_published INTEGER DEFAULT 0;
    v_model VARCHAR;
    v_layer VARCHAR;
    v_schema VARCHAR;
    v_table VARCHAR;
    v_strategy VARCHAR;
    v_key VARCHAR;
    publish_error EXCEPTION (-20001, 'publish aborted: see OPS.RUN_LOG details');
    manifest CURSOR FOR
        SELECT model, layer, prod_schema, prod_table, strategy, merge_key
        FROM {{db}}.OPS.PUBLISH_MANIFEST
        ORDER BY publish_order, model;
BEGIN
    IF (:MODE NOT IN ('incremental', 'initial')) THEN
        failed_checks := 'bad mode ' || :MODE;
        RAISE publish_error;
    END IF;

    -- 1. Audit gate
    SELECT COUNT_IF(is_blocking_failure),
           LISTAGG(IFF(is_blocking_failure, check_name || '=' || failures, NULL), '; ')
      INTO :blocking_failures, :failed_checks
      FROM {{db}}.SILVER_STAGE.AUDIT_GATE;
    IF (blocking_failures > 0) THEN
        INSERT INTO {{db}}.OPS.RUN_LOG (run_id, component, mode, status, started_at, ended_at, details)
            SELECT :RUN_ID, 'publish', :MODE, 'AUDIT_FAILED', :started, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ,
                   OBJECT_CONSTRUCT('failed_checks', :failed_checks);
        RETURN OBJECT_CONSTRUCT('status', 'AUDIT_FAILED', 'failed_checks', :failed_checks);
    END IF;

    SELECT COUNT(*), MAX(max_loaded_at) INTO :cs_rows, :new_wm FROM {{db}}.SILVER_STAGE.CHANGESET;
    IF (cs_rows = 0) THEN
        INSERT INTO {{db}}.OPS.RUN_LOG (run_id, component, mode, status, started_at, ended_at, details)
            SELECT :RUN_ID, 'publish', :MODE, 'SKIPPED', :started, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ,
                   OBJECT_CONSTRUCT('reason', 'empty changeset');
        RETURN OBJECT_CONSTRUCT('status', 'SKIPPED', 'reason', 'empty changeset');
    END IF;

    -- 2. Publish, all-or-nothing
    BEGIN TRANSACTION;
    FOR m IN manifest DO
        v_model := UPPER(m.model);
        v_layer := UPPER(m.layer);
        v_schema := UPPER(m.prod_schema);
        v_table := UPPER(m.prod_table);
        v_strategy := m.strategy;
        v_key := UPPER(m.merge_key);
        stage_rel := '{{db}}.' || v_layer || '_STAGE.' || v_model;
        prod_rel := '{{db}}.' || v_schema || '.' || v_table;

        -- Column lists come from the PROD table (gen_prod_ddl.py keeps stage and prod identical).
        SELECT LISTAGG('"' || column_name || '"', ', ') WITHIN GROUP (ORDER BY ordinal_position),
               LISTAGG(IFF(column_name = :v_key, NULL, '"' || column_name || '" = s."' || column_name || '"'), ', ')
                   WITHIN GROUP (ORDER BY ordinal_position),
               LISTAGG('s."' || column_name || '"', ', ') WITHIN GROUP (ORDER BY ordinal_position),
               LISTAGG(IFF(column_name = :v_key, NULL, 'NOT EQUAL_NULL(t."' || column_name || '", s."' || column_name || '")'), ' OR ')
                   WITHIN GROUP (ORDER BY ordinal_position)
          INTO :col_list, :set_list, :src_list, :diff_cond
          FROM {{db}}.INFORMATION_SCHEMA.COLUMNS
         WHERE table_schema = :v_schema AND table_name = :v_table;
        IF (COALESCE(col_list, '') = '') THEN
            failed_checks := 'prod table missing: ' || prod_rel;
            RAISE publish_error;
        END IF;
        n_del := 0;
        n_ins := 0;
        n_merge := 0;

        IF (v_strategy = 'by_nct') THEN
            IF (:MODE = 'initial') THEN
                stmt := 'DELETE FROM ' || prod_rel;
            ELSE
                stmt := 'DELETE FROM ' || prod_rel || ' WHERE nct_id IN (SELECT nct_id FROM {{db}}.SILVER_STAGE.CHANGESET)';
            END IF;
            EXECUTE IMMEDIATE :stmt;
            n_del := SQLROWCOUNT;
            stmt := 'INSERT INTO ' || prod_rel || ' (' || col_list || ') SELECT ' || col_list || ' FROM ' || stage_rel;
            EXECUTE IMMEDIATE :stmt;
            n_ins := SQLROWCOUNT;

        ELSEIF (v_strategy = 'merge') THEN
            stmt := 'MERGE INTO ' || prod_rel || ' t USING ' || stage_rel || ' s ON t."' || v_key || '" = s."' || v_key || '"'
                 -- Only rewrite rows whose content changed: keeps change tracking quiet, so the
                 -- Cortex Search service re-embeds only changed docs and DMFs see real changes.
                 || ' WHEN MATCHED AND (' || COALESCE(NULLIF(diff_cond, ''), 'FALSE') || ') THEN UPDATE SET ' || set_list
                 || ' WHEN NOT MATCHED THEN INSERT (' || col_list || ') VALUES (' || src_list || ')';
            EXECUTE IMMEDIATE :stmt;
            n_merge := SQLROWCOUNT;
            -- nct_id-keyed merge tables: drop rows for studies deleted upstream.
            IF (v_key = 'NCT_ID') THEN
                stmt := 'DELETE FROM ' || prod_rel
                     || ' WHERE nct_id IN (SELECT nct_id FROM {{db}}.SILVER_STAGE.CHANGESET WHERE is_deleted)';
                EXECUTE IMMEDIATE :stmt;
                n_del := SQLROWCOUNT;
            END IF;

        ELSEIF (v_strategy = 'full') THEN
            stmt := 'DELETE FROM ' || prod_rel;
            EXECUTE IMMEDIATE :stmt;
            n_del := SQLROWCOUNT;
            stmt := 'INSERT INTO ' || prod_rel || ' (' || col_list || ') SELECT ' || col_list || ' FROM ' || stage_rel;
            EXECUTE IMMEDIATE :stmt;
            n_ins := SQLROWCOUNT;

        ELSE
            failed_checks := 'unknown strategy ' || v_strategy || ' for ' || v_model;
            RAISE publish_error;
        END IF;

        INSERT INTO {{db}}.OPS.PUBLISH_LOG (run_id, mode, prod_table, strategy, rows_deleted, rows_inserted, rows_merged, published_at)
            VALUES (:RUN_ID, :MODE, :prod_rel, :v_strategy, :n_del, :n_ins, :n_merge, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ);
        tables_published := tables_published + 1;
    END FOR;

    -- 3. Advance the watermark (never backwards; unchanged when the changeset was empty).
    MERGE INTO {{db}}.OPS.TRANSFORM_WATERMARK w
    USING (SELECT 'ctg' AS pipeline, :new_wm AS wm) s ON w.pipeline = s.pipeline
    WHEN MATCHED THEN UPDATE SET published_through = GREATEST(w.published_through, COALESCE(s.wm, w.published_through)),
                                 run_id = :RUN_ID, updated_at = CURRENT_TIMESTAMP()::TIMESTAMP_NTZ
    WHEN NOT MATCHED AND s.wm IS NOT NULL THEN INSERT (pipeline, published_through, run_id, updated_at)
                          VALUES (s.pipeline, s.wm, :RUN_ID, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ);

    INSERT INTO {{db}}.OPS.RUN_LOG (run_id, component, mode, status, started_at, ended_at, rows_new_versions, details)
        SELECT :RUN_ID, 'publish', :MODE, 'SUCCEEDED', :started, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ, :cs_rows,
               OBJECT_CONSTRUCT('tables', :tables_published, 'published_through', :new_wm);
    COMMIT;
    RETURN OBJECT_CONSTRUCT('status', 'SUCCEEDED', 'changeset', :cs_rows, 'tables', :tables_published,
                            'published_through', :new_wm);
EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        INSERT INTO {{db}}.OPS.RUN_LOG (run_id, component, mode, status, started_at, ended_at, details)
            SELECT :RUN_ID, 'publish', :MODE, 'FAILED', :started, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ,
                   OBJECT_CONSTRUCT('sqlcode', :SQLCODE, 'sqlerrm', :SQLERRM, 'context', :failed_checks,
                                    'table', :prod_rel, 'statement', LEFT(:stmt, 2000));
        RAISE;
END;
$$;
