select
    {{ sid("nct_id", "'detailed_description'") }} as id,
    nct_id,
    p:protocolSection:descriptionModule:detailedDescription::varchar as description
from {{ ref('stg_study') }}
where p:protocolSection:descriptionModule:detailedDescription is not null
