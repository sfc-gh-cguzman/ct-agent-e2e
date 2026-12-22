select
    {{ sid("s.nct_id", "'milestone'", "pe.index", "mi.index", "a.index") }} as id,
    s.nct_id,
    {{ rg_id("s.nct_id", "'Participant Flow'", "-1", "a.value:groupId") }} as result_group_id,
    a.value:groupId::varchar as ctgov_group_code,
    mi.value:type::varchar as title,
    pe.value:title::varchar as period,
    a.value:comment::varchar as description,
    try_to_number(a.value:numSubjects::varchar) as count,
    mi.value:comment::varchar as milestone_description,
    a.value:numUnits::varchar as count_units
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:participantFlowModule:periods) pe,
     lateral flatten(input => pe.value:milestones) mi,
     lateral flatten(input => mi.value:achievements) a
