select distinct
    nct_id,
    {{ sponsor_key('name') }} as sponsor_key,
    lead_or_collaborator as sponsor_role
from {{ ref('sponsors') }}
where name is not null
