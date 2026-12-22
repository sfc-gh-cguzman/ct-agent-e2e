{{ config(materialized='table', schema='SILVER_STAGE', tags=['changeset']) }}
{#-
  The unit of work for one run: every NCT ID with a RAW version loaded after the last
  successful publish. Materialized (not ephemeral) because OPS.PUBLISH_CHANGESET deletes
  prod rows by exactly this key set and advances the watermark to MAX(max_loaded_at).

  mode=initial: every study in STUDY_CURRENT.
-#}
{% if var('mode') == 'initial' %}
select
    c.nct_id,
    c.is_deleted,
    c.loaded_at as max_loaded_at,
    'initial' as change_type
from {{ source('raw', 'study_current') }} c
{% else %}
with wm as (
    select coalesce(max(published_through), '1900-01-01'::timestamp_ntz) as published_through
    from {{ source('ops', 'transform_watermark') }}
    where pipeline = '{{ var("pipeline") }}'
),
changed as (
    select v.nct_id, max(v.loaded_at) as max_loaded_at, count(*) as versions
    from {{ source('raw', 'study_versions') }} v, wm
    where v.loaded_at > wm.published_through
    group by 1
)
select
    ch.nct_id,
    c.is_deleted,
    ch.max_loaded_at,
    case
        when c.is_deleted then 'deleted'
        when not exists (
            select 1 from {{ source('raw', 'study_versions') }} p, wm
            where p.nct_id = ch.nct_id and p.loaded_at <= wm.published_through
        ) then 'new'
        else 'updated'
    end as change_type
from changed ch
join {{ source('raw', 'study_current') }} c on c.nct_id = ch.nct_id
{% endif %}
{% if var('sample_rows', none) %}
-- CI / PR environments: deterministic sample of the changeset
qualify row_number() over (order by hash(nct_id)) <= {{ var('sample_rows') | int }}
{% endif %}
