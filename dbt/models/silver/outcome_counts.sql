select
    {{ sid("s.nct_id", "'outcome_count'", "o.index", "d.index", "n.index") }} as id,
    s.nct_id,
    {{ sid("s.nct_id", "'outcome'", "o.index") }} as outcome_id,
    {{ rg_id("s.nct_id", "'Outcome'", "o.index", "n.value:groupId") }} as result_group_id,
    n.value:groupId::varchar as ctgov_group_code,
    'Measure' as scope,
    d.value:units::varchar as units,
    try_to_number(n.value:value::varchar) as count
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:outcomeMeasuresModule:outcomeMeasures) o,
     lateral flatten(input => o.value:denoms) d,
     lateral flatten(input => d.value:counts) n
