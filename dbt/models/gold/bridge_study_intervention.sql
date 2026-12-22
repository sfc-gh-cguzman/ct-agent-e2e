select distinct
    nct_id,
    mesh_id as intervention_key,
    (mesh_type = 'mesh-list') as is_direct
from {{ ref('browse_interventions') }}
where mesh_id is not null
qualify row_number() over (partition by nct_id, mesh_id order by (mesh_type = 'mesh-list') desc) = 1
