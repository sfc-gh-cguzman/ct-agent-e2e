{#- Interventions list the arm labels they belong to; resolve label -> design group. -#}
with arms as (
    select s.nct_id, f.index as arm_idx, f.value:label::varchar as label
    from {{ ref('stg_study') }} s,
         lateral flatten(input => s.p:protocolSection:armsInterventionsModule:armGroups) f
),
iv as (
    select s.nct_id, i.index as iv_idx, l.value::varchar as label
    from {{ ref('stg_study') }} s,
         lateral flatten(input => s.p:protocolSection:armsInterventionsModule:interventions) i,
         lateral flatten(input => i.value:armGroupLabels) l
)
select distinct
    {{ sid("iv.nct_id", "'dgi'", "arms.arm_idx", "iv.iv_idx") }} as id,
    iv.nct_id,
    {{ sid("iv.nct_id", "'design_group'", "arms.arm_idx") }} as design_group_id,
    {{ sid("iv.nct_id", "'intervention'", "iv.iv_idx") }} as intervention_id
from iv
join arms on arms.nct_id = iv.nct_id and arms.label = iv.label
