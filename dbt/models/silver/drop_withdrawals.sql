select
    {{ sid("s.nct_id", "'drop_withdrawal'", "pe.index", "dw.index", "r.index") }} as id,
    s.nct_id,
    {{ rg_id("s.nct_id", "'Participant Flow'", "-1", "r.value:groupId") }} as result_group_id,
    r.value:groupId::varchar as ctgov_group_code,
    pe.value:title::varchar as period,
    dw.value:type::varchar as reason,
    try_to_number(r.value:numSubjects::varchar) as count
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:participantFlowModule:periods) pe,
     lateral flatten(input => pe.value:dropWithdraws) dw,
     lateral flatten(input => dw.value:reasons) r
