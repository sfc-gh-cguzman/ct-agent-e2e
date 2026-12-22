{#- Shared across studies -> publish strategy 'merge' on sponsor_key. Built from the
    changeset slice; existing keys are updated, new keys inserted, nothing is deleted. -#}
select
    {{ sponsor_key('name') }} as sponsor_key,
    any_value(trim(name)) as sponsor_name,
    mode(agency_class) as agency_class
from {{ ref('sponsors') }}
where name is not null
group by 1
