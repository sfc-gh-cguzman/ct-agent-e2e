{#- Studies the weekly reconcile tombstoned (vanished from the API). -#}
select
    cs.nct_id,
    cs.max_loaded_at as detected_at,
    c.last_update_post_date as last_known_update_post_date
from {{ ref('changeset') }} cs
join {{ source('raw', 'study_current') }} c on c.nct_id = cs.nct_id
where cs.is_deleted
