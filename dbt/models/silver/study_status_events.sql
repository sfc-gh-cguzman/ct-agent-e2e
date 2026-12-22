{#- One row per overall_status transition (incl. first registration and deletion). -#}
-- Keeps rows for deleted studies (tombstone + prior history): audited against the full
-- changeset, not only live studies (see audit/audit_gate.sql).
{{ config(meta={'keeps_deleted_studies': true}) }}
with h as (
    select nct_id, valid_from, is_deleted, overall_status,
           lag(overall_status) over (partition by nct_id order by valid_from) as prev_status,
           row_number() over (partition by nct_id order by valid_from) as rn
    from {{ ref('study_history') }}
)
select
    {{ sid("nct_id", "valid_from", "'status_event'") }} as id,
    nct_id,
    valid_from as event_date,
    prev_status as from_status,
    iff(is_deleted, 'DELETED', overall_status) as to_status,
    case when is_deleted then 'deleted' when rn = 1 then 'first_seen' else 'status_change' end as event_type
from h
where rn = 1 or is_deleted or coalesce(prev_status, '') <> coalesce(overall_status, '')
