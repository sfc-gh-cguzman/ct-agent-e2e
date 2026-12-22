select
    {{ sid("s.nct_id", "'design_outcome'", "'primary'", "f.index") }} as id,
    s.nct_id,
    'primary' as outcome_type,
    f.value:measure::varchar as measure,
    f.value:timeFrame::varchar as time_frame,
    null::number as population,
    f.value:description::varchar as description
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:outcomesModule:primaryOutcomes) f
union all
select
    {{ sid("s.nct_id", "'design_outcome'", "'secondary'", "f.index") }} as id,
    s.nct_id,
    'secondary' as outcome_type,
    f.value:measure::varchar as measure,
    f.value:timeFrame::varchar as time_frame,
    null::number as population,
    f.value:description::varchar as description
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:outcomesModule:secondaryOutcomes) f
union all
select
    {{ sid("s.nct_id", "'design_outcome'", "'other'", "f.index") }} as id,
    s.nct_id,
    'other' as outcome_type,
    f.value:measure::varchar as measure,
    f.value:timeFrame::varchar as time_frame,
    null::number as population,
    f.value:description::varchar as description
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:outcomesModule:otherOutcomes) f
