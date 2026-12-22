with s as (select nct_id, p:protocolSection:designModule:designInfo as d from {{ ref('stg_study') }})
select
    {{ sid("nct_id", "'design'") }} as id,
    nct_id,
    d:allocation::varchar as allocation,
    d:interventionModel::varchar as intervention_model,
    d:observationalModel::varchar as observational_model,
    d:primaryPurpose::varchar as primary_purpose,
    d:timePerspective::varchar as time_perspective,
    d:maskingInfo:masking::varchar as masking,
    d:maskingInfo:maskingDescription::varchar as masking_description,
    d:interventionModelDescription::varchar as intervention_model_description,
    coalesce(array_contains('PARTICIPANT'::variant, d:maskingInfo:whoMasked), false) as subject_masked,
    coalesce(array_contains('CARE_PROVIDER'::variant, d:maskingInfo:whoMasked), false) as caregiver_masked,
    coalesce(array_contains('INVESTIGATOR'::variant, d:maskingInfo:whoMasked), false) as investigator_masked,
    coalesce(array_contains('OUTCOMES_ASSESSOR'::variant, d:maskingInfo:whoMasked), false) as outcomes_assessor_masked
from s
where d is not null
