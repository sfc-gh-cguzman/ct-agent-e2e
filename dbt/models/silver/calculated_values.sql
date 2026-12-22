{#- AACT calculated_values, derived from the payload directly so it never depends on
    other slice models being built first. -#}
with s as (
    select nct_id, p,
           p:protocolSection:statusModule as st,
           p:protocolSection:eligibilityModule as e,
           p:protocolSection:outcomesModule as om
    from {{ ref('stg_study') }}
),
loc as (
    select s.nct_id,
           count(f.value) as n_fac,
           boolor_agg(f.value:country::varchar = 'United States') as has_us
    from s, lateral flatten(input => s.p:protocolSection:contactsLocationsModule:locations, outer => true) f
    group by 1
),
ae as (
    select s.nct_id,
           sum(g.value:seriousNumAffected::number) as sae,
           sum(g.value:otherNumAffected::number) as nsae
    from s, lateral flatten(input => s.p:resultsSection:adverseEventsModule:eventGroups, outer => true) g
    group by 1
)
select
    {{ sid("s.nct_id", "'calculated_values'") }} as id,
    s.nct_id,
    loc.n_fac::number as number_of_facilities,
    ae.nsae::float as number_of_nsae_subjects,
    ae.sae::float as number_of_sae_subjects,
    year({{ ctg_date('st:studyFirstSubmitDate') }})::number as registered_in_calendar_year,
    iff(st:primaryCompletionDateStruct:type::varchar = 'ACTUAL',
        datediff(month, {{ ctg_date('st:startDateStruct:date') }}, {{ ctg_date('st:primaryCompletionDateStruct:date') }}),
        null)::float as actual_duration,
    coalesce(s.p:hasResults::boolean, false) as were_results_reported,
    datediff(month, {{ ctg_date('st:primaryCompletionDateStruct:date') }},
             {{ ctg_date('st:resultsFirstSubmitDate') }})::float as months_to_report_results,
    coalesce(loc.has_us, false) as has_us_facility,
    (loc.n_fac = 1) as has_single_facility,
    {{ age_num('e:minimumAge') }}::float as minimum_age_num,
    {{ age_num('e:maximumAge') }}::float as maximum_age_num,
    {{ age_unit('e:minimumAge') }} as minimum_age_unit,
    {{ age_unit('e:maximumAge') }} as maximum_age_unit,
    coalesce(array_size(om:primaryOutcomes), 0)::float as number_of_primary_outcomes_to_measure,
    coalesce(array_size(om:secondaryOutcomes), 0)::float as number_of_secondary_outcomes_to_measure,
    coalesce(array_size(om:otherOutcomes), 0)::float as number_of_other_outcomes_to_measure
from s
left join loc on loc.nct_id = s.nct_id
left join ae on ae.nct_id = s.nct_id
