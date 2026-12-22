select
    {{ sid("s.nct_id", "'link'", "f.index") }} as id,
    s.nct_id,
    f.value:url::varchar as url,
    f.value:label::varchar as description
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:referencesModule:seeAlsoLinks) f
