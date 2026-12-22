{#- Current payload for every non-deleted study in the changeset. -#}
select
    c.nct_id,
    c.payload as p,
    c.version_hash,
    c.loaded_at
from {{ source('raw', 'study_current') }} c
join {{ ref('changeset') }} cs on cs.nct_id = c.nct_id
where not c.is_deleted
