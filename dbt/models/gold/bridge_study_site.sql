select
    nct_id,
    {{ site_key('name', 'city', 'state', 'country') }} as site_key,
    any_value(status) as recruitment_status,
    count(*) as facility_rows
from {{ ref('facilities') }}
group by 1, 2
