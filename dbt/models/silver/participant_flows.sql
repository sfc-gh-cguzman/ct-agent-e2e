with s as (select nct_id, p:resultsSection:participantFlowModule as pf from {{ ref('stg_study') }})
select
    {{ sid("nct_id", "'participant_flow'") }} as id,
    nct_id,
    pf:recruitmentDetails::varchar as recruitment_details,
    pf:preAssignmentDetails::varchar as pre_assignment_details,
    pf:typeUnitsAnalyzed::varchar as units_analyzed
from s
where pf is not null
