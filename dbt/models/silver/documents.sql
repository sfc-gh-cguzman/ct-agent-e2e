{#- AACT documents = referencesModule.availIpds (available IPD/study documents). -#}
select
    {{ sid("s.nct_id", "'document'", "f.index") }} as id,
    s.nct_id,
    f.value:id::varchar as document_id,
    f.value:type::varchar as document_type,
    f.value:url::varchar as url,
    f.value:comment::varchar as comment
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:referencesModule:availIpds) f
