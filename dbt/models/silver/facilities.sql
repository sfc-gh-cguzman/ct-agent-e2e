select
    {{ sid("s.nct_id", "'facility'", "f.index") }} as id,
    s.nct_id,
    f.value:status::varchar as status,
    f.value:facility::varchar as name,
    f.value:city::varchar as city,
    f.value:state::varchar as state,
    f.value:zip::varchar as zip,
    f.value:country::varchar as country,
    f.value:geoPoint:lat::float as latitude,
    f.value:geoPoint:lon::float as longitude
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:contactsLocationsModule:locations) f
