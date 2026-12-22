{#- Every group a results module defines. outcome_id is set for outcome-measure groups.
    id = rg_id(nct_id, result_type, outcome ordinal or -1, ctgov group code) - the same
    expression child tables use for result_group_id. -#}
select {{ rg_id("s.nct_id", "'Participant Flow'", "-1", "g.value:id") }} as id, s.nct_id,
       g.value:id::varchar as ctgov_group_code, 'Participant Flow' as result_type,
       g.value:title::varchar as title, g.value:description::varchar as description, null::number as outcome_id
from {{ ref('stg_study') }} s, lateral flatten(input => s.p:resultsSection:participantFlowModule:groups) g
union all
select {{ rg_id("s.nct_id", "'Baseline'", "-1", "g.value:id") }}, s.nct_id,
       g.value:id::varchar, 'Baseline', g.value:title::varchar, g.value:description::varchar, null
from {{ ref('stg_study') }} s, lateral flatten(input => s.p:resultsSection:baselineCharacteristicsModule:groups) g
union all
select {{ rg_id("s.nct_id", "'Outcome'", "o.index", "g.value:id") }}, s.nct_id,
       g.value:id::varchar, 'Outcome', g.value:title::varchar, g.value:description::varchar,
       {{ sid("s.nct_id", "'outcome'", "o.index") }}
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:outcomeMeasuresModule:outcomeMeasures) o,
     lateral flatten(input => o.value:groups) g
union all
select {{ rg_id("s.nct_id", "'Reported Event'", "-1", "g.value:id") }}, s.nct_id,
       g.value:id::varchar, 'Reported Event', g.value:title::varchar, g.value:description::varchar, null
from {{ ref('stg_study') }} s, lateral flatten(input => s.p:resultsSection:adverseEventsModule:eventGroups) g
