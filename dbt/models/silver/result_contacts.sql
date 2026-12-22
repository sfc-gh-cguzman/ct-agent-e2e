with s as (select nct_id, p:resultsSection:moreInfoModule:pointOfContact as c from {{ ref('stg_study') }})
select
    {{ sid("nct_id", "'result_contact'") }} as id,
    nct_id,
    c:organization::varchar as organization,
    c:title::varchar as name,
    c:phone::varchar as phone,
    c:email::varchar as email,
    c:phoneExt::varchar as extension
from s
where c is not null
