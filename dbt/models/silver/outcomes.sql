select
    {{ sid("s.nct_id", "'outcome'", "o.index") }} as id,
    s.nct_id,
    o.value:type::varchar as outcome_type,
    o.value:title::varchar as title,
    o.value:description::varchar as description,
    o.value:timeFrame::varchar as time_frame,
    o.value:populationDescription::varchar as population,
    {{ ctg_date('o.value:anticipatedPostingDate') }} as anticipated_posting_date,
    left(o.value:anticipatedPostingDate::varchar, 7) as anticipated_posting_month_year,
    o.value:unitOfMeasure::varchar as units,
    o.value:typeUnitsAnalyzed::varchar as units_analyzed,
    o.value:dispersionType::varchar as dispersion_type,
    o.value:paramType::varchar as param_type,
    o.value:reportingStatus::varchar as reporting_status
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:outcomeMeasuresModule:outcomeMeasures) o
