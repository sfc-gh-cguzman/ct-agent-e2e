with s as (select nct_id, p:resultsSection:moreInfoModule:certainAgreement as a from {{ ref('stg_study') }})
select
    {{ sid("nct_id", "'result_agreement'") }} as id,
    nct_id,
    a:piSponsorEmployee::boolean as pi_employee,
    a:otherDetails::varchar as agreement,
    a:restrictionType::varchar as restriction_type,
    a:restrictiveAgreement::boolean as restrictive_agreement
from s
where a is not null
