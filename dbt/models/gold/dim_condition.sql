select
    mesh_id as condition_key,
    any_value(mesh_term) as mesh_term,
    any_value(downcase_mesh_term) as downcase_mesh_term
from {{ ref('browse_conditions') }}
where mesh_id is not null
group by 1
