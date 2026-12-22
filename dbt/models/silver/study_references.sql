select
    {{ sid("s.nct_id", "'reference'", "f.index") }} as id,
    s.nct_id,
    f.value:pmid::varchar as pmid,
    f.value:type::varchar as reference_type,
    f.value:citation::varchar as citation
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:referencesModule:references) f
