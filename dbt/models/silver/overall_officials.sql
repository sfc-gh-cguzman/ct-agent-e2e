select
    {{ sid("s.nct_id", "'overall_official'", "f.index") }} as id,
    s.nct_id,
    f.value:role::varchar as role,
    f.value:name::varchar as name,
    f.value:affiliation::varchar as affiliation
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:contactsLocationsModule:overallOfficials) f
