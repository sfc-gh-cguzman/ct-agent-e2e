select
    {{ sid("nct_id", "'brief_summary'") }} as id,
    nct_id,
    p:protocolSection:descriptionModule:briefSummary::varchar as description
from {{ ref('stg_study') }}
where p:protocolSection:descriptionModule:briefSummary is not null
