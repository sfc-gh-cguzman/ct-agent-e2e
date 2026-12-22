select
    {{ sid("s.nct_id", "'reported_event'", "'serious'", "e.index", "st.index") }} as id,
    s.nct_id,
    {{ rg_id("s.nct_id", "'Reported Event'", "-1", "st.value:groupId") }} as result_group_id,
    st.value:groupId::varchar as ctgov_group_code,
    s.p:resultsSection:adverseEventsModule:timeFrame::varchar as time_frame,
    'serious' as event_type,
    st.value:numAffected::number as subjects_affected,
    st.value:numAtRisk::number as subjects_at_risk,
    s.p:resultsSection:adverseEventsModule:description::varchar as description,
    st.value:numEvents::number as event_count,
    e.value:organSystem::varchar as organ_system,
    e.value:term::varchar as adverse_event_term,
    {{ to_num('s.p:resultsSection:adverseEventsModule:frequencyThreshold') }} as frequency_threshold,
    e.value:sourceVocabulary::varchar as vocab,
    e.value:assessmentType::varchar as assessment
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:adverseEventsModule:seriousEvents) e,
     lateral flatten(input => e.value:stats) st
union all
select
    {{ sid("s.nct_id", "'reported_event'", "'other'", "e.index", "st.index") }} as id,
    s.nct_id,
    {{ rg_id("s.nct_id", "'Reported Event'", "-1", "st.value:groupId") }} as result_group_id,
    st.value:groupId::varchar as ctgov_group_code,
    s.p:resultsSection:adverseEventsModule:timeFrame::varchar as time_frame,
    'other' as event_type,
    st.value:numAffected::number as subjects_affected,
    st.value:numAtRisk::number as subjects_at_risk,
    s.p:resultsSection:adverseEventsModule:description::varchar as description,
    st.value:numEvents::number as event_count,
    e.value:organSystem::varchar as organ_system,
    e.value:term::varchar as adverse_event_term,
    {{ to_num('s.p:resultsSection:adverseEventsModule:frequencyThreshold') }} as frequency_threshold,
    e.value:sourceVocabulary::varchar as vocab,
    e.value:assessmentType::varchar as assessment
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:resultsSection:adverseEventsModule:otherEvents) e,
     lateral flatten(input => e.value:stats) st
