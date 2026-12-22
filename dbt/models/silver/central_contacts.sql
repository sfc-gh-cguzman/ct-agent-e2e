select
    {{ sid("s.nct_id", "'central_contact'", "f.index") }} as id,
    s.nct_id,
    iff(f.index = 0, 'primary', 'backup') as contact_type,
    f.value:name::varchar as name,
    f.value:phone::varchar as phone,
    f.value:email::varchar as email,
    f.value:phoneExt::varchar as phone_extension,
    f.value:role::varchar as role
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:protocolSection:contactsLocationsModule:centralContacts) f
