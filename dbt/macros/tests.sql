{#-
  Values must be members of the CT.gov enum type, read from the latest
  OPS.API_SCHEMA_SNAPSHOTS row (captured by every incremental ingest). Because the
  allowed set comes from the API itself, a new enum value fails here only when the API
  did NOT announce it - i.e. real data drift, not an API release.
-#}
{% test accepted_api_enum(model, column_name, enum_type) %}
with allowed as (
    select e.value::varchar as v
    from (
        select fields from {{ source('ops', 'api_schema_snapshots') }}
        order by captured_at desc limit 1
    ) s,
    lateral flatten(input => s.fields:enums:"{{ enum_type }}") e
)
select {{ column_name }} as value, count(*) as n
from {{ model }}
where {{ column_name }} is not null
  and {{ column_name }} not in (select v from allowed)
group by 1
{% endtest %}


{#- Each slash-separated token must be a member of the enum (studies.phase = 'PHASE1/PHASE2'). -#}
{% test accepted_api_enum_list(model, column_name, enum_type, separator='/', extra_values=[]) %}
with allowed as (
    select e.value::varchar as v
    from (
        select fields from {{ source('ops', 'api_schema_snapshots') }}
        order by captured_at desc limit 1
    ) s,
    lateral flatten(input => s.fields:enums:"{{ enum_type }}") e
    {% for x in extra_values %} union all select '{{ x }}'{% endfor %}
)
select t.value::varchar as value, count(*) as n
from {{ model }} m, lateral split_to_table(m.{{ column_name }}, '{{ separator }}') t
where m.{{ column_name }} is not null
  and t.value::varchar not in (select v from allowed)
group by 1
{% endtest %}


{#- Fails the build when the API removed/retyped a field SILVER consumes. -#}
{% test no_breaking_api_drift(model) %}
select path, change_kind, old_value, new_value, consumed_module
from {{ model }}
where is_breaking
{% endtest %}


{#- Composite uniqueness (avoids a dbt_utils dependency, which would need hub egress). -#}
{% test unique_combination(model, columns) %}
select {{ columns | join(', ') }}, count(*) as n
from {{ model }}
group by {{ columns | join(', ') }}
having count(*) > 1
{% endtest %}


{#- SCD2: at most one current row per key and no overlapping validity windows. -#}
{% test scd2_valid(model, key, valid_from='valid_from', valid_to='valid_to', is_current='is_current') %}
with c as (
    select {{ key }}, count_if({{ is_current }}) as n_current
    from {{ model }} group by 1 having n_current > 1
),
o as (
    select a.{{ key }}
    from {{ model }} a
    join {{ model }} b
      on a.{{ key }} = b.{{ key }} and a.{{ valid_from }} < b.{{ valid_from }}
     and coalesce(a.{{ valid_to }}, '9999-12-31'::date) > b.{{ valid_from }}
)
select {{ key }}, 'multiple_current' as problem from c
union all
select {{ key }}, 'overlap' from o
{% endtest %}
