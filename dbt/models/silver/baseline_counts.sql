select
    {{ sid("s.nct_id", "'baseline_count'", "d.index", "n.index") }} as id,
    s.nct_id,
    {{ rg_id("s.nct_id", "'Baseline'", "-1", "n.value:groupId") }} as result_group_id,
    n.value:groupId::varchar as ctgov_group_code,
    d.value:units::varchar as units,
    'overall' as scope,
    try_to_number(n.value:value::varchar) as count
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:baselineCharacteristicsModule:denoms) d,
     lateral flatten(input => d.value:counts) n
