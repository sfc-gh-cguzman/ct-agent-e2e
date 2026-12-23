# CT.gov v2 pipeline - runbook

Everything below runs as `CTG_PIPELINE_ADMIN` unless noted. Replace `<conn>` with
your `snow` connection name. Examples use the PROD target ([Targets](#targets)). Health first, always:

```sql
SELECT * FROM CTG_PROD.OPS.V_PIPELINE_HEALTH;
SELECT * FROM CTG_PROD.OPS.V_RUN_HISTORY ORDER BY started_at DESC LIMIT 14;
SELECT * FROM CTG_PROD.OPS.RUN_LOG ORDER BY started_at DESC LIMIT 20;
```

## Daily operation (nothing to do)

`T_ROOT` fires 15:30 UTC (CT.gov refreshes ~09:00 ET). Saturday runs reconcile first.
`T_FINALIZER` emails alerts@example.com on any task failure; alerts email on
freshness SLO (>= 30h since last publish), DMF expectation violations, and API schema change.

```sql
-- graph runs (last 2 days)
SELECT name, state, return_value, error_message, scheduled_time
FROM TABLE(CTG_PROD.INFORMATION_SCHEMA.TASK_HISTORY(
    SCHEDULED_TIME_RANGE_START => DATEADD('day', -2, CURRENT_TIMESTAMP()), RESULT_LIMIT => 1000))
WHERE database_name = 'CTG_PROD' ORDER BY scheduled_time DESC;
```

## Failure playbooks

Every step is idempotent and the watermark only moves inside a successful publish, so the
default fix is: **fix the cause, then re-run the graph** (`EXECUTE TASK CTG_PROD.OPS.T_ROOT;`).
A re-run picks up everything not yet published.

| Symptom | Where to look | Action |
|---|---|---|
| `T_ROOT` failed, ingest `FAILED` with HTTP errors | `RUN_LOG.details:error`, `details:http_retries` | CT.gov outage/rate limit. Client retries 8x with backoff; just re-run later. |
| ingest `FAILED`: `fetched N < countTotal M` | `RUN_LOG` | API set shrank mid-paging (rare, during CT.gov refresh). Re-run. |
| ingest `SKIPPED` every day | `V_PIPELINE_HEALTH.api_data_timestamp` | API not refreshing upstream. Force: `EXECUTE CODE BUNDLE CTG_PROD.OPS.CTG_INGEST ENTRYPOINT='main.py' ARGUMENTS=('--mode','incremental','--force');` |
| reconcile aborted (`< 98%` or `> 2%`) | `RUN_LOG` component=ingest mode=reconcile | Safety stop - API returned a truncated list or a mass deletion. Inspect; re-run next week or manually. Never lower the guards to "make it pass". |
| `T_DBT_BUILD` failed: test failure | dbt output in task history / `EXECUTE DBT PROJECT` query | Prod untouched. Real data issue → fix model/test; enum test → see API drift below. |
| `T_DBT_BUILD` failed: contract error | dbt output | A model's columns changed without updating `_silver.yml`/`_gold.yml`. Regenerate contracts + prod DDL (see "Changing a model"). |
| `T_PUBLISH` failed: `AUDIT_FAILED` | `RUN_LOG` component=publish `details:failed_checks`; `SELECT * FROM CTG_PROD.SILVER_STAGE.AUDIT_GATE WHERE failures > 0` | Prod untouched, watermark unchanged; next run retries a larger changeset. Fix the model, re-run. |
| `T_PUBLISH` failed: SQL error | `RUN_LOG.details` (`statement`, `table`) | Transaction rolled back. Usually prod table out of sync with stage → redeploy DCM (`scripts/gen_prod_ddl.py`). |
| `breaking API drift` | `SELECT * FROM CTG_PROD.OPS.API_SCHEMA_DRIFT WHERE is_breaking` | CT.gov removed/retyped a consumed field. Update the model, then backfill the affected column with a full rebuild (below). RAW keeps full JSON, nothing is lost. |
| Budget email (80% of 150 credits) | `SELECT * FROM CTG_PROD.OPS.V_COST_DAILY ORDER BY usage_date DESC` | Find the component; full rebuilds and search re-embeds are the big ones. |

Pause the pipeline: change `STARTED` → `SUSPENDED` on `T_ROOT` in
`dcm/sources/definitions/tasks.sql` and deploy. (`ALTER TASK ... SUSPEND` is undone by the
next DCM deploy, which reasserts `STARTED`.)

## Common procedures

### Re-land specific studies
```sql
USE WAREHOUSE CTG_INGEST_WH;
EXECUTE CODE BUNDLE CTG_PROD.OPS.CTG_INGEST ENTRYPOINT = 'main.py'
  ARGUMENTS = ('--mode', 'ids', '--ids', 'NCT01234567,NCT07654321');
```
New versions are picked up by the next daily run (or `EXECUTE TASK CTG_PROD.OPS.T_ROOT`).

### Full rebuild (new column backfill, model logic change, disaster recovery)
RAW holds every version, so SILVER/GOLD are fully reproducible. **Run as `CTG_PIPELINE_ADMIN`**:
the dbt profile uses `CURRENT_ROLE()`, so running from another role (e.g. SYSADMIN) creates
stage objects the publish procedure (owner's rights) cannot read.
```sql
USE ROLE CTG_PIPELINE_ADMIN;
USE WAREHOUSE CTG_TRANSFORM_WH;   -- SMALL: ~2 min build, ~5 min publish
EXECUTE DBT PROJECT CTG_PROD.OPS.CTG_DBT ARGS = 'build --vars "{mode: initial, run_id: rebuild-YYYYMMDD}"';
SELECT * FROM CTG_PROD.SILVER_STAGE.AUDIT_GATE WHERE failures > 0;   -- must be empty
CALL CTG_PROD.OPS.PUBLISH_CHANGESET('rebuild-YYYYMMDD', 'initial');
```
Do it between daily runs (the graph must not overlap a publish). Search docs and dims are
published by change-aware merge, so a rebuild only re-embeds documents whose text changed;
no AI functions run in the build.

### Changing a model
1. Edit the SQL. **Append new columns at the end** (contracts are positional; DCM cannot
   reorder prod columns).
2. Update the contract: build the model once in a PR env, then
   `python scripts/gen_contracts.py --conn <conn> --layer silver|gold` (keeps descriptions/tests).
3. `python scripts/gen_prod_ddl.py` → commit `dcm/sources/definitions/prod_tables.sql`.
4. Open a PR: CI builds `+state:modified+` in a clone and shows the DCM plan.
5. After merge: if the change affects existing rows, run a full rebuild.

### Disaster rebuild from the API
`scripts/backfill.sql` (11 parallel partitions, ~8 min) → `--mode seed-watermark` →
`--mode schema-snapshot` (if `OPS.API_SCHEMA_SNAPSHOTS` is empty) → full rebuild →
`scripts/backfill_cleanup.sql`.

### Change the Cortex Search definition
`CREATE OR REPLACE CORTEX SEARCH SERVICE` (edit `dcm/post_deploy_pipeline.sql`) re-embeds the
whole corpus (~606k docs, ~287M tokens, ~7 credits, ~7 min). `SHARE.CTG_STUDY_SEARCH` is the
Marketplace CKE: replacing it breaks consumers that have installed the listing until it is
rebuilt, and suspending or dropping it breaks their apps outright. Prefer changing
`study_search_docs` (only changed docs re-embed via the incremental refresh) over changing the
service definition. Batch definition changes to pay for one re-embed.

### AI evals
```bash
python evals/run_evals.py --conn <conn> --gate      # writes OPS.EVAL_RESULTS
```

## Targets

| | PROD |
|---|---|
| Account | `<ORGNAME>-<ACCOUNTNAME>` (`dcm/manifest.yml`, GitHub repo variable `SNOWFLAKE_ACCOUNT`) |
| Database | `CTG_PROD` (DCM-defined) |
| DCM project | `CTG_ADMIN.PROJECTS.CTG_PIPELINE_PROD` |
| Owner role | `CTG_PIPELINE_ADMIN` |
| Warehouses | `CTG_INGEST_WH`, `CTG_TRANSFORM_WH` |
| EAI / email | `CTG_CTGOV_EAI` / `CTG_EMAIL_INT` |
| Network rule | `CTG_ADMIN.NET.CTGOV_API_EGRESS` |
| Account roles | `CTG_READER`, `CTG_ENGINEER` |
| Alerts, email, DMFs, cost views, budget | yes |
| Time Travel | 7 days |
| dbt env | `prod` |
| Bootstrap | `bootstrap/00_account_bootstrap.sql` |

To deploy into another account (for example, a pre-existing database owned by a role
without CREATE ROLE / CREATE WAREHOUSE), add a target and a templating configuration in
`dcm/manifest.yml`. The flags `manage_database`, `account_roles`, `manage_warehouses`,
`alerts`, `dmfs`, `account_usage` and `retention_days` switch features per target; add a
matching environment in `dbt/env.yml`.

Companion scripts (`dcm/post_deploy*.sql`, `scripts/backfill*.sql`) take `snow sql -D` variables;
each file's header lists the PROD values.

## First-time setup (kept for rebuilds)

Before step 1, replace `alerts@example.com` (bootstrap, `dcm/manifest.yml`,
`dcm/post_deploy.sql`, `dbt/models/gold/_gold.yml`) and the account identifier in
`dcm/manifest.yml`.

1. `snow sql -c <conn> --role ACCOUNTADMIN -f bootstrap/00_account_bootstrap.sql`
2. `cd dcm && snow dcm plan --target PROD --save-output -c <conn> --role CTG_PIPELINE_ADMIN` → review → `snow dcm deploy --target PROD --alias <tag> ...`
3. `snow sql -c <conn> -f dcm/post_deploy.sql -D db=CTG_PROD -D role=CTG_PIPELINE_ADMIN -D email_int=CTG_EMAIL_INT` (budget)
4. `CONN=<conn> scripts/deploy_bundle.sh v001`
5. `snow dbt deploy CTG_DBT --source dbt --database CTG_PROD --schema OPS -c <conn> --role CTG_PIPELINE_ADMIN`
6. Backfill (`scripts/backfill.sql`, `-D` vars in its header), seed watermark, full rebuild + initial publish (above)
7. `snow sql -c <conn> -f dcm/post_deploy_pipeline.sql -D db=CTG_PROD -D role=CTG_PIPELINE_ADMIN -D transform_wh=CTG_TRANSFORM_WH` (search)
8. CI: set `<OWNER>/<REPO>` in `bootstrap/10_ci_oidc.sql`, apply as ACCOUNTADMIN, and set the
   GitHub repository variable `SNOWFLAKE_ACCOUNT` (the only connection setting the workflows need).
   Workflows ship manual-only (`workflow_dispatch`); uncomment the `on:` triggers to run them on PRs / merges.
