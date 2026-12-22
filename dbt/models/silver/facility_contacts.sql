{#- Location contacts that are not investigators (AACT splits those into facility_investigators). -#}
select
    {{ sid("s.nct_id", "'facility_contact'", "l.index", "c.index") }} as id,
    s.nct_id,
    {{ sid("s.nct_id", "'facility'", "l.index") }} as facility_id,
    iff(row_number() over (partition by s.nct_id, l.index order by c.index) = 1, 'primary', 'backup') as contact_type,
    c.value:name::varchar as name,
    c.value:email::varchar as email,
    c.value:phone::varchar as phone,
    c.value:phoneExt::varchar as phone_extension
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:contactsLocationsModule:locations) l,
     lateral flatten(input => l.value:contacts) c
where coalesce(c.value:role::varchar, 'CONTACT') = 'CONTACT'
