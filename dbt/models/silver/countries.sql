with current_c as (
    select distinct s.nct_id, f.value:country::varchar as name, false as removed
    from {{ ref('stg_study') }} s,
         lateral flatten(input => s.p:protocolSection:contactsLocationsModule:locations) f
    where f.value:country is not null
),
removed_c as (
    select distinct s.nct_id, f.value::varchar as name, true as removed
    from {{ ref('stg_study') }} s,
         lateral flatten(input => s.p:derivedSection:miscInfoModule:removedCountries) f
)
select {{ sid("nct_id", "'country'", "name", "removed") }} as id, nct_id, name, removed
from (select * from current_c union all select * from removed_c)
