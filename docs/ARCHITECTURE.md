# ClinicalTrials.gov v2 → Snowflake: architecture

Daily, incremental, JSON-first ingestion of the ClinicalTrials.gov v2 API into Snowflake,
modeled into an AACT-compatible relational core (SILVER) and an AI-shaped consumption layer
(GOLD: star schema, search corpus, semantic view) and a SHARE schema that is the
consumer contract for the Marketplace listing (Cortex Knowledge Extension + secure views).
Everything is code: DCM for infrastructure, a Code Bundle for ingest, dbt for transforms,
GitHub Actions for CI/CD.

```
 clinicaltrials.gov/api/v2 ──(EAI, HTTPS)──► CTG_INGEST Code Bundle (Python, warehouse compute)
                                             │ NDJSON.gz pages → @RAW.LANDING
                                             ▼
 RAW   STUDY_VERSIONS (append-only, hash-deduped, tombstones) · STUDY_CURRENT · NCT_ALIASES
                                             │ changeset = versions loaded after OPS.TRANSFORM_WATERMARK
                                             ▼
 dbt   SILVER_STAGE / GOLD_STAGE slices (contracts + tests + unit tests) ─► AUDIT_GATE view
                                             │ OPS.PUBLISH_CHANGESET (one transaction)
                                             ▼
 SILVER  45 AACT-compatible tables + STUDY_HISTORY (SCD2) + status events + deletions
 GOLD    FACT_STUDY_V1 · dims · bridges · STUDY_SEARCH_DOCS
         CTG_STUDIES_SV (internal semantic view)
 SHARE   STUDIES (wide) · STUDY_SITES · STUDY_CONDITIONS · STUDY_SPONSORS · STUDY_PAYLOAD (secure views)
         CTG_STUDIES_SV (consumer semantic view) · CTG_STUDY_SEARCH (Cortex Search = CKE)
 OPS     watermarks · RUN_LOG · PUBLISH_LOG · API schema snapshots/drift · eval results ·
         health/cost/DQ views · alerts · task DAG
```

## Objects

| Layer | Where | Owner / managed by |
|---|---|---|
| Account bootstrap (role, ON ACCOUNT grants, EAI, email integration, DCM project object) | `bootstrap/00_account_bootstrap.sql` | ACCOUNTADMIN, run once |
| Database, schemas, warehouses, stages, file format, tags, roles, RAW/OPS tables, prod SILVER/GOLD tables, publish proc, tasks, alerts, OPS views, DMFs, semantic views, SHARE secure views | `dcm/` → `CTG_ADMIN.PROJECTS.CTG_PIPELINE_PROD` | DCM (`snow dcm plan/deploy`) |
| Budget (tag-based) | `dcm/post_deploy.sql` | ACCOUNTADMIN companion script |
| Cortex Search service (`SHARE.CTG_STUDY_SEARCH`) | `dcm/post_deploy_pipeline.sql` | pipeline role companion script |
| Ingest code | `bundles/ctg_ingest/` → `CTG_PROD.OPS.CTG_INGEST` | `scripts/deploy_bundle.sh` (CREATE/ALTER CODE BUNDLE) |
| Transforms | `dbt/` → `CTG_PROD.OPS.CTG_DBT` | `snow dbt deploy` |
| CI/CD | `.github/workflows/`, `scripts/ci/`, `bootstrap/10_ci_oidc.sql` | GitHub Actions + OIDC |

Everything is owned by `CTG_PIPELINE_ADMIN` (granted to SYSADMIN). Consumers get
`CTG_READER` (SILVER + GOLD + SHARE + semantic views + search); engineers get `CTG_ENGINEER`
(+ RAW + OPS).

## Ingest (Code Bundle)

* **Why a Code Bundle**: versioned, CI-deployable Python (`CREATE CODE BUNDLE ... FROM @stage`,
  `ALTER ... ADD VERSION`) with an injected Snowpark session - no stored-procedure handler
  boilerplate, no IMPORTS juggling, same code runs locally (`SNOWFLAKE_CONNECTION_NAME=...
  python main.py`). Standard library only (`urllib`), so no package egress is needed; the
  EAI allows exactly `clinicaltrials.gov:443`.
* **Incremental driver**: `AREA[LastUpdatePostDate]RANGE[watermark - 3 days, MAX]`, cursor
  pagination (`pageToken`, 1,000/page). The 3-day overlap absorbs late-posted updates; the
  hash dedup makes the overlap free.
* **Version gate**: `/version.dataTimestamp` (CT.gov refreshes once a day, ~09:00 ET). If it is
  not newer than the stored watermark the run is `SKIPPED` - no pages fetched.
* **Hashing**: SHA-256 of canonical JSON (sorted keys) with volatile paths removed.
  `derivedSection.miscInfoModule.versionHolder` is the API snapshot date and is identical
  (today) on every record every day; hashing it would make every re-read study look changed.
* **Landing**: each page → NDJSON.gz envelope `{nct_id, version_hash, study}` →
  `@RAW.LANDING/<mode>/dt=<date>/run=<run_id>/part-NNNNN.json.gz` → `COPY` into
  `LANDING_BUFFER` → one transaction: insert versions whose hash differs from
  `STUDY_CURRENT` (or whose current row is a tombstone), merge `STUDY_CURRENT`, merge aliases.
  A run that fetched fewer rows than the API's `countTotal` fails rather than load partially.
* **Weekly reconcile** (Saturdays, inside the daily root task so it never overlaps a publish):
  lists every NCT ID (fields=NCTId, ~4 min), tombstones studies that vanished (guarded: abort
  if the list is < 98% of `/stats/size` or would tombstone > 2%), re-lands missing or
  resurrected IDs, prunes landing files older than 14 days.
* **Schema snapshot**: `/studies/metadata` (454 fields) + `/studies/enums` (41 types) flattened
  and structure-hashed (descriptions excluded) every run; a new row only when the structure
  changes. Feeds `OPS.API_SCHEMA_DRIFT`, enum-driven dbt tests, and an alert.
* **Backfill**: 11 `StudyFirstPostDate` partitions (47k-74k studies each, verified to sum to
  `/stats/size`) as parallel children of a one-off task graph (`scripts/backfill.sql`). 606,601
  studies in ~8 minutes wall clock, 0 HTTP retries.

## Transform (dbt, write-audit-publish)

* **Changeset, not streams**: `SILVER_STAGE.CHANGESET` = NCT IDs with a RAW version loaded after
  `OPS.TRANSFORM_WATERMARK.published_through`. Every model builds only those studies.
  `mode=initial` builds all studies (first load / rebuild / backfill of a new column).
* **Invariant**: ingest and publish never overlap. Both run serially in one task graph; the
  backfill completes before the first build. This is what makes a timestamp watermark safe
  (a long ingest transaction committing older `loaded_at` values after a publish would
  otherwise be skipped).
* **Write**: dbt builds per-run slices into `SILVER_STAGE` / `GOLD_STAGE` with **enforced
  contracts** on every published model (name + type of every column), plus 240+ data tests
  (PK/FK, enum membership read live from the API snapshot, SCD2 validity) and 5 unit tests.
* **Audit**: `SILVER_STAGE.AUDIT_GATE` (dbt view, generated from the dbt graph) adds
  publish-level invariants: no slice row outside the changeset, `studies` = live changeset,
  `fact_study_v1` = `studies`, no empty search documents, no breaking API drift, shrink guard
  on full rebuilds.
* **Publish**: `OPS.PUBLISH_CHANGESET(run_id, mode)` reads `OPS.PUBLISH_MANIFEST` (dbt seed)
  and, in **one transaction**, applies each table's strategy, logs row counts to
  `OPS.PUBLISH_LOG`, and advances the watermark (never backwards). Any blocking audit failure
  → `AUDIT_FAILED`, nothing written, the next run retries the same (larger) changeset.

| Strategy | Used for | Semantics |
|---|---|---|
| `by_nct` | 51 study-grain tables | delete prod rows for changeset NCT IDs, insert the slice |
| `merge` | dims, search docs | upsert on key, **only rows whose content differs** (keeps change tracking quiet → Cortex Search re-embeds only changed docs); nct-keyed tables also drop deleted studies |
| `full` | (reserved for small aggregates) | replace |

* **Prod DDL is generated** from the dbt contracts + manifest (`scripts/gen_prod_ddl.py` →
  `dcm/sources/definitions/prod_tables.sql`), so stage and prod columns cannot drift; CI fails
  if the committed DDL is stale.

## Data model

* **SILVER** keeps AACT table and column names (familiar to anyone who knows AACT) with
  deterministic `id`s (`HASH` of the natural JSON path - stable across rebuilds, unlike AACT
  serials). Month-precision dates resolve to the last day of the month (AACT convention), raw
  text stays in `*_month_year`. Additions: `mesh_id` on browse tables, `large_documents`
  (protocol/SAP/ICF PDFs with CDN URLs), `version_hash`/`source_loaded_at` lineage columns.
* **History**: `STUDY_HISTORY` is SCD2 over tracked attributes (status, enrollment, phase, key
  dates, lead sponsor, results), derived from every RAW version rather than a dbt snapshot,
  so it is deterministic under replays. `valid_from` = source LastUpdatePostDate; history
  starts at first ingest. `STUDY_STATUS_EVENTS` and `STUDY_DELETIONS` derive from it.
* **GOLD**: `FACT_STUDY_V1` (public, versioned dbt model - breaking changes ship as `_V2`
  alongside), sponsor/condition/intervention/site dims (MeSH-keyed where possible), bridges,
  `STUDY_SEARCH_DOCS`. The pipeline is domain-neutral: no therapeutic-area logic and no
  LLM calls in the daily build (no therapeutic-area enrichment). Downstream consumers add their own classification on top of SHARE.
* **Serving (internal)**: `GOLD.CTG_STUDIES_SV` semantic view (5 tables: study, sponsors,
  conditions + bridges; synonyms, AI SQL instructions).
* **Serving (Marketplace / CKE)**: the `SHARE` schema is the only thing a listing's share should
  grant. `STUDIES` is one wide row per study (lead sponsor, collaborator array, direct MeSH
  conditions/interventions as arrays, design, dates, eligibility, `STUDY_URL`, `DATA_AS_OF`);
  `STUDY_SITES`, `STUDY_CONDITIONS` (incl. MeSH ancestors) and `STUDY_SPONSORS` (with role)
  carry the many-to-many detail; `STUDY_PAYLOAD` is the full CT.gov record (VARIANT) with
  personal contact details removed. All are secure views keyed by `NCT_ID`, so GOLD can be
  refactored without changing the listing. `SHARE.CTG_STUDIES_SV` is the consumer semantic view
  over them. `SHARE.CTG_STUDY_SEARCH` is the CKE: hybrid search (arctic-embed-m-v1.5, PRIMARY KEY
  for incremental refresh, 11 filterable attributes, `SOURCE_URL` citations, 1-day target lag,
  30-min serving auto-suspend) over `GOLD.STUDY_SEARCH_DOCS` (title, acronym, conditions,
  interventions, keywords, sponsor, summary, eligibility). Surrogate keys and version hashes are
  deliberately not shared. Sites with no facility name are kept as one
  unnamed site per location, so every study with facilities has geography.

## Orchestration and observability

```
T_ROOT (15:30 UTC daily; Sat: reconcile first) → T_DBT_BUILD → T_PUBLISH
T_FINALIZER (always): RUN_LOG row + email on any task failure
```
Return values carry `<run_id>|<pending_versions>` down the graph; the
build is skipped when there is nothing to publish. Alerts: freshness SLO (30h, hourly check,
de-duplicated), DMF expectation violations, API schema change. Views: `V_PIPELINE_HEALTH`,
`V_RUN_HISTORY`, `V_COST_DAILY` (warehouses, AI functions, search, DMFs, serverless),
`V_COST_PER_RUN` (query-tag attribution), `V_DQ_EXPECTATIONS`. Budget: 150 credits/month over
everything tagged `COST_CENTER = clinical_trials` (warehouses + database).

## CI/CD

* `ci.yml` (PRs): ruff, pytest, `dbt parse`, prod-DDL drift check, DCM plan against PROD with a
  destructive-change guard, and a **PR environment**: zero-copy clone `CTG_PR_<n>` of PROD
  (cloned tasks/alerts suspended), the PR's dbt project deployed into it, `+state:modified+`
  built on a 2,000-study sample, audit gate checked. Dropped on close (`pr-cleanup.yml`, plus
  a daily janitor for clones > 3 days).
* `deploy.yml` (main): DCM plan+guard+deploy, companion objects, Code Bundle version, dbt
  project version, AI eval gate on PROD.
* Auth: GitHub OIDC → Snowflake Workload Identity Federation (`bootstrap/10_ci_oidc.sql`); no
  stored credentials. Separate PR and deploy service users (OIDC subjects must match exactly).

## AI evals

`evals/run_evals.py` → `OPS.EVAL_RESULTS`: Cortex Search recall@10 on labeled landmark-trial
queries (descriptive + acronym lookups), and semantic-view metric consistency vs. direct SQL for
both the internal and the SHARE semantic views. Gate = floor + max regression vs the last PROD
baseline. Baseline (2026-10-10): recall@10 0.80 (12/15), SV consistency 1.0 (8/8; 7 checks after the enrichment check was removed).

## Known limitations / decisions

* PII governance (contact names/emails/phones in `*_contacts`, `overall_officials`) deferred by
  decision; Cortex Search does not enforce masking policies, so contacts are excluded from
  the search corpus by construction.
* The publish procedure and semantic view are rendered against `CTG_PROD`; PR clones validate
  through dbt + the audit gate, not by calling publish.
* All `*_at` NTZ columns are in the account timezone (America/Los_Angeles), written via
  `CURRENT_TIMESTAMP()::TIMESTAMP_NTZ` in SQL and the Snowflake clock in Python.
* `SNOWFLAKE.CORE.FRESHNESS` rejects TIMESTAMP_NTZ and custom DMFs cannot call
  `CURRENT_TIMESTAMP`; freshness is enforced by the SLO alert instead of a DMF.
