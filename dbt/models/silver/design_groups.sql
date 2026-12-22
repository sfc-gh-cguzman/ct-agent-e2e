select
    {{ sid("s.nct_id", "'design_group'", "f.index") }} as id,
    s.nct_id,
    f.value:type::varchar as group_type,
    f.value:label::varchar as title,
    f.value:description::varchar as description
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:armsInterventionsModule:armGroups) f
