select
    {{ sid("s.nct_id", "'ipd_info_type'", "f.index") }} as id,
    s.nct_id,
    f.value::varchar as name
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:ipdSharingStatementModule:infoTypes) f
