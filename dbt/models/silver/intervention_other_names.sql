select
    {{ sid("s.nct_id", "'intervention_other_name'", "i.index", "o.index") }} as id,
    s.nct_id,
    {{ sid("s.nct_id", "'intervention'", "i.index") }} as intervention_id,
    o.value::varchar as name
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:armsInterventionsModule:interventions) i,
     lateral flatten(input => i.value:otherNames) o
