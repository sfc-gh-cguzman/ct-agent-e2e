{#- MeSH terms from derivedSection.interventionBrowseModule. mesh_id is an addition to AACT
    (stable normalization key for GOLD dims and graph edges). -#}
select
    {{ sid("s.nct_id", "'browse_intervention'", "'list'", "f.index") }} as id,
    s.nct_id,
    f.value:term::varchar as mesh_term,
    lower(f.value:term::varchar) as downcase_mesh_term,
    'mesh-list' as mesh_type,
    f.value:id::varchar as mesh_id
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:derivedSection:interventionBrowseModule:meshes) f
union all
select
    {{ sid("s.nct_id", "'browse_intervention'", "'ancestor'", "f.index") }},
    s.nct_id,
    f.value:term::varchar,
    lower(f.value:term::varchar),
    'mesh-ancestor',
    f.value:id::varchar
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:derivedSection:interventionBrowseModule:ancestors) f
