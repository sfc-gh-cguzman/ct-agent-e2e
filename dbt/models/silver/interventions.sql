select
    {{ sid("s.nct_id", "'intervention'", "f.index") }} as id,
    s.nct_id,
    f.value:type::varchar as intervention_type,
    f.value:name::varchar as name,
    f.value:description::varchar as description
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:armsInterventionsModule:interventions) f
