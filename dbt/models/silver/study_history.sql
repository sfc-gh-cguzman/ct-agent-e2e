{#-
  SCD2 history of tracked study attributes, derived from every RAW version (not a dbt
  snapshot, so replays/backfills are deterministic). Rebuilt in full per changed NCT ID.

  valid_from = the source LastUpdatePostDate of the version (tombstones: detection date).
  Consecutive versions with an identical tracked-attribute hash collapse into one row.
  History starts at first ingest: backfilled studies have one version.
-#}
-- Keeps rows for deleted studies (tombstone + prior history): audited against the full
-- changeset, not only live studies (see audit/audit_gate.sql).
{{ config(meta={'keeps_deleted_studies': true}) }}
with v as (
    select
        v.nct_id,
        v.is_deleted,
        v.loaded_at,
        iff(v.is_deleted, v.loaded_at::date, coalesce(v.last_update_post_date, v.loaded_at::date)) as valid_from,
        v.payload:protocolSection:statusModule:overallStatus::varchar as overall_status,
        v.payload:protocolSection:designModule:enrollmentInfo:count::number as enrollment,
        v.payload:protocolSection:designModule:enrollmentInfo:type::varchar as enrollment_type,
        array_to_string(v.payload:protocolSection:designModule:phases, '/') as phase,
        {{ ctg_date('v.payload:protocolSection:statusModule:startDateStruct:date') }} as start_date,
        {{ ctg_date('v.payload:protocolSection:statusModule:primaryCompletionDateStruct:date') }} as primary_completion_date,
        {{ ctg_date('v.payload:protocolSection:statusModule:completionDateStruct:date') }} as completion_date,
        v.payload:protocolSection:sponsorCollaboratorsModule:leadSponsor:name::varchar as lead_sponsor,
        coalesce(v.payload:hasResults::boolean, false) as has_results,
        v.version_hash
    from {{ source('raw', 'study_versions') }} v
    join {{ ref('changeset') }} cs on cs.nct_id = v.nct_id
),
per_day as (
    -- several versions can share a source date; keep the last one loaded
    select *,
           sha2(concat_ws('|', coalesce(overall_status, ''), coalesce(enrollment::varchar, ''),
                          coalesce(enrollment_type, ''), coalesce(phase, ''), coalesce(start_date::varchar, ''),
                          coalesce(primary_completion_date::varchar, ''), coalesce(completion_date::varchar, ''),
                          coalesce(lead_sponsor, ''), has_results::varchar, is_deleted::varchar), 256) as attr_hash
    from v
    qualify row_number() over (partition by nct_id, valid_from order by loaded_at desc) = 1
),
changes as (
    select *,
           lag(attr_hash) over (partition by nct_id order by valid_from, loaded_at) as prev_hash
    from per_day
),
islands as (
    select * from changes where prev_hash is null or prev_hash <> attr_hash
)
select
    {{ sid("nct_id", "valid_from") }} as id,
    nct_id,
    valid_from,
    lead(valid_from) over (partition by nct_id order by valid_from) as valid_to,
    (lead(valid_from) over (partition by nct_id order by valid_from) is null and not is_deleted) as is_current,
    is_deleted,
    overall_status,
    enrollment,
    enrollment_type,
    phase,
    start_date,
    primary_completion_date,
    completion_date,
    lead_sponsor,
    has_results,
    attr_hash,
    version_hash,
    loaded_at
from islands
