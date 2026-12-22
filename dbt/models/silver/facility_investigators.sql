select
    {{ sid("s.nct_id", "'facility_investigator'", "l.index", "c.index") }} as id,
    s.nct_id,
    {{ sid("s.nct_id", "'facility'", "l.index") }} as facility_id,
    c.value:role::varchar as role,
    c.value:name::varchar as name
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:contactsLocationsModule:locations) l,
     lateral flatten(input => l.value:contacts) c
where coalesce(c.value:role::varchar, 'CONTACT') <> 'CONTACT'
