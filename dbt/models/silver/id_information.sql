with s as (select nct_id, p:protocolSection:identificationModule as im from {{ ref('stg_study') }})
select {{ sid("nct_id", "'org_study_id'") }} as id, nct_id,
       'org_study_id' as id_source, im:orgStudyIdInfo:id::varchar as id_value,
       im:orgStudyIdInfo:type::varchar as id_type, null::varchar as id_type_description,
       im:orgStudyIdInfo:link::varchar as id_link
from s where im:orgStudyIdInfo:id is not null
union all
select {{ sid("s.nct_id", "'secondary_id'", "f.index") }}, s.nct_id,
       'secondary_id', f.value:id::varchar, f.value:type::varchar, f.value:domain::varchar, f.value:link::varchar
from s, lateral flatten(input => s.im:secondaryIdInfos) f
union all
select {{ sid("s.nct_id", "'nct_alias'", "f.index") }}, s.nct_id,
       'nct_alias', f.value::varchar, null, null, null
from s, lateral flatten(input => s.im:nctIdAliases) f
