{#- Site identity = normalized (name, city, state, country). Free-text names vary between
    studies, so this is a best-effort grain; lat/lon come from CT.gov geocoding. Facilities
    without a name (~6% of rows) are kept as one unnamed site per location, so studies that
    only disclose city/country still have geography. -#}
select
    {{ site_key('name', 'city', 'state', 'country') }} as site_key,
    any_value(name) as site_name,
    any_value(city) as city,
    any_value(state) as state,
    any_value(country) as country,
    avg(latitude) as latitude,
    avg(longitude) as longitude
from {{ ref('facilities') }}
group by 1
