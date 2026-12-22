with s as (
    select nct_id, p:protocolSection:sponsorCollaboratorsModule:responsibleParty as r from {{ ref('stg_study') }}
)
select
    {{ sid("nct_id", "'responsible_party'") }} as id,
    nct_id,
    r:type::varchar as responsible_party_type,
    r:investigatorFullName::varchar as name,
    r:investigatorTitle::varchar as title,
    r:oldOrganization::varchar as organization,
    r:investigatorAffiliation::varchar as affiliation,
    r:oldNameTitle::varchar as old_name_title
from s
where r is not null
