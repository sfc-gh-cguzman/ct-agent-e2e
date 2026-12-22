{#-
  Write-audit-publish gate. Read by OPS.PUBLISH_CHANGESET before it touches prod: any row
  with blocking = true and failures > 0 aborts the publish (prod untouched, watermark not
  advanced, the next run retries the same changeset).

  Per-slice checks are GENERATED from the dbt graph: every model tagged 'publish' that has
  an nct_id column gets a "no rows outside the changeset" check, so a new SILVER/GOLD model
  is audited without editing this file. Live studies only, unless the model sets
  meta.keeps_deleted_studies (study_history, study_status_events keep tombstone rows).
  dbt tests (contracts, uniqueness, FKs, enums, SCD2)
  have already passed by the time this runs - this view adds publish-level invariants that
  single-model tests cannot express.
-#}
{{ config(materialized='view', schema='SILVER_STAGE') }}
-- depends_on: {{ ref('changeset') }}
-- depends_on: {{ ref('studies') }}
-- depends_on: {{ ref('fact_study', v=1) }}
-- depends_on: {{ ref('study_search_docs') }}
-- depends_on: {{ ref('api_schema_drift') }}

{%- set slices = [] -%}
{%- if execute -%}
  {%- for n in graph.nodes.values() -%}
    {%- if n.resource_type == 'model' and 'publish' in n.tags and n.config.materialized == 'table'
          and 'nct_id' in n.columns and n.name not in ('study_deletions') -%}
      {%- do slices.append(n) -%}
    {%- endif -%}
  {%- endfor -%}
{%- endif %}

with cs as (
    select nct_id, is_deleted from {{ ref('changeset') }}
),
cs_live as (
    select nct_id from cs where not is_deleted
),
prod_studies as (
    select count(*) as n from {{ source('silver', 'studies') }}
),
checks as (
{%- for n in slices | sort(attribute='name') %}
    select '{{ n.name }}: rows outside changeset' as check_name,
           count(*) as failures, true as blocking, null::varchar as details
    from {{ n.relation_name }} t
    {#- SCD2-style models keep rows for deleted studies (meta.keeps_deleted_studies). #}
    where t.nct_id not in (select nct_id from {{ 'cs' if n.config.meta.get('keeps_deleted_studies') else 'cs_live' }})
    union all
{%- endfor %}
    select 'studies = live changeset', abs((select count(*) from {{ ref('studies') }}) - (select count(*) from cs_live)),
           true, 'every non-deleted changeset study must produce exactly one studies row'
    union all
    select 'fact_study_v1 = studies', abs((select count(*) from {{ ref('fact_study', v=1) }}) - (select count(*) from {{ ref('studies') }})),
           true, null
    union all
    select 'search docs with empty doc_text', (select count(*) from {{ ref('study_search_docs') }} where coalesce(trim(doc_text), '') = ''),
           true, null
    union all
    select 'breaking API drift', (select count(*) from {{ ref('api_schema_drift') }} where is_breaking),
           true, 'see OPS.API_SCHEMA_DRIFT'
    union all
{%- if var('mode') == 'initial' %}
    -- full rebuild must not shrink prod by more than 2% (truncated RAW, bad filter, ...)
    select 'initial rebuild shrink guard',
           iff((select n from prod_studies) > 0
               and (select count(*) from cs_live) < 0.98 * (select n from prod_studies), 1, 0),
           true, 'live changeset vs current SILVER.STUDIES'
{%- else %}
    -- an incremental touching > 25% of studies is unusual (API reprocessing?) - flag, do not block
    select 'incremental changeset size',
           iff((select n from prod_studies) > 0 and (select count(*) from cs) > 0.25 * (select n from prod_studies), 1, 0),
           false, (select count(*) from cs)::varchar || ' studies in changeset'
{%- endif %}
)
select check_name, failures, blocking, details, (failures > 0 and blocking) as is_blocking_failure,
       current_timestamp()::timestamp_ntz as evaluated_at
from checks
