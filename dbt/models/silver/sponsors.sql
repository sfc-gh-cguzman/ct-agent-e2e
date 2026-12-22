select
    {{ sid("s.nct_id", "'sponsor_lead'") }} as id,
    s.nct_id,
    s.p:protocolSection:sponsorCollaboratorsModule:leadSponsor:class::varchar as agency_class,
    'lead' as lead_or_collaborator,
    s.p:protocolSection:sponsorCollaboratorsModule:leadSponsor:name::varchar as name
from {{ ref('stg_study') }} s
where s.p:protocolSection:sponsorCollaboratorsModule:leadSponsor is not null
union all
select
    {{ sid("s.nct_id", "'sponsor_collab'", "f.index") }},
    s.nct_id,
    f.value:class::varchar,
    'collaborator',
    f.value:name::varchar
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:sponsorCollaboratorsModule:collaborators) f
