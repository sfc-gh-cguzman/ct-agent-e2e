select
    {{ sid("s.nct_id", "'keyword'", "f.index") }} as id,
    s.nct_id,
    f.value::varchar as name,
    lower(f.value::varchar) as downcase_name
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:conditionsModule:keywords) f
