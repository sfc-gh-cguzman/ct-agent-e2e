{#- One row per study: the analytics/AI contract. Versioned (v1) and public - breaking
    changes ship as fact_study_v2 alongside v1 with a deprecation date. -#}
with s as (select * from {{ ref('studies') }}),
d as (select * from {{ ref('designs') }}),
e as (select * from {{ ref('eligibilities') }}),
cv as (select * from {{ ref('calculated_values') }}),
lead_sp as (
    select nct_id, any_value(name) as name, any_value(agency_class) as agency_class
    from {{ ref('sponsors') }} where lead_or_collaborator = 'lead' group by 1
),
collab as (
    select nct_id, count(*) as n from {{ ref('sponsors') }} where lead_or_collaborator = 'collaborator' group by 1
),
ctry as (
    select nct_id, count(distinct name) as n_countries,
           listagg(distinct name, '; ') within group (order by name) as countries
    from {{ ref('countries') }} where not removed group by 1
),
itypes as (
    select nct_id, listagg(distinct intervention_type, '|') within group (order by intervention_type) as types
    from {{ ref('interventions') }} group by 1
),
conds as (
    select nct_id, listagg(name, '; ') within group (order by id) as names, count(*) as n
    from {{ ref('conditions') }} group by 1
)
select
    s.nct_id,
    s.brief_title,
    s.official_title,
    s.acronym,
    s.study_type,
    s.overall_status,
    {{ status_group('s.overall_status') }} as status_group,
    s.phase,
    {{ phase_group('s.phase') }} as phase_group,
    d.primary_purpose,
    d.allocation,
    d.intervention_model,
    d.masking,
    s.enrollment,
    s.enrollment_type,
    s.start_date,
    year(s.start_date) as start_year,
    s.primary_completion_date,
    s.completion_date,
    s.study_first_posted_date,
    s.results_first_posted_date,
    s.last_update_posted_date,
    s.has_results,
    cv.months_to_report_results,
    cv.actual_duration as duration_months,
    {{ sponsor_key('lead_sp.name') }} as lead_sponsor_key,
    lead_sp.name as lead_sponsor_name,
    lead_sp.agency_class as lead_sponsor_class,
    coalesce(collab.n, 0) as number_of_collaborators,
    coalesce(cv.number_of_facilities, 0) as number_of_sites,
    coalesce(ctry.n_countries, 0) as number_of_countries,
    ctry.countries,
    cv.has_us_facility as has_us_site,
    s.is_fda_regulated_drug,
    s.is_fda_regulated_device,
    s.is_unapproved_device,
    s.has_dmc,
    e.gender,
    e.healthy_volunteers,
    {{ age_years('cv.minimum_age_num', 'cv.minimum_age_unit') }} as minimum_age_years,
    {{ age_years('cv.maximum_age_num', 'cv.maximum_age_unit') }} as maximum_age_years,
    itypes.types as intervention_types,
    coalesce(conds.n, 0) as number_of_conditions,
    conds.names as conditions,
    'https://clinicaltrials.gov/study/' || s.nct_id as study_url,
    s.version_hash,
    s.source_loaded_at
from s
left join d on d.nct_id = s.nct_id
left join e on e.nct_id = s.nct_id
left join cv on cv.nct_id = s.nct_id
left join lead_sp on lead_sp.nct_id = s.nct_id
left join collab on collab.nct_id = s.nct_id
left join ctry on ctry.nct_id = s.nct_id
left join itypes on itypes.nct_id = s.nct_id
left join conds on conds.nct_id = s.nct_id
