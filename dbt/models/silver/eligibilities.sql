with s as (select nct_id, p:protocolSection:eligibilityModule as e from {{ ref('stg_study') }})
select
    {{ sid("nct_id", "'eligibility'") }} as id,
    nct_id,
    e:samplingMethod::varchar as sampling_method,
    e:sex::varchar as gender,
    coalesce(e:minimumAge::varchar, 'N/A') as minimum_age,
    coalesce(e:maximumAge::varchar, 'N/A') as maximum_age,
    e:healthyVolunteers::boolean as healthy_volunteers,
    e:studyPopulation::varchar as population,
    e:eligibilityCriteria::varchar as criteria,
    e:genderDescription::varchar as gender_description,
    e:genderBased::boolean as gender_based,
    coalesce(array_contains('ADULT'::variant, e:stdAges), false) as adult,
    coalesce(array_contains('CHILD'::variant, e:stdAges), false) as child,
    coalesce(array_contains('OLDER_ADULT'::variant, e:stdAges), false) as older_adult
from s
where e is not null
