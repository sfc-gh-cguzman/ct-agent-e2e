{#-
  Field-level diff between the two most recent API schema snapshots
  (OPS.API_SCHEMA_SNAPSHOTS, written by the ingest bundle only when the structure hash changes).

  change_kind: added | removed | type_changed | enum_values_added | enum_values_removed
  is_breaking: removed / type_changed / enum_values_removed in a module SILVER consumes
               (seed ctgov_consumed_modules). Additions are informational: RAW keeps the full
               JSON, so a new field can be modeled later and backfilled by a replay.
-#}
{{ config(materialized='view', schema='OPS') }}

with snaps as (
    select snapshot_hash, captured_at, fields,
           row_number() over (order by captured_at desc) as rn
    from {{ source('ops', 'api_schema_snapshots') }}
),
cur as (select * from snaps where rn = 1),
prev as (select * from snaps where rn = 2),
f_cur as (
    select f.value:path::varchar as path, f.value:type::varchar as type, f.value:source_type::varchar as source_type
    from cur, lateral flatten(input => cur.fields:fields) f
),
f_prev as (
    select f.value:path::varchar as path, f.value:type::varchar as type, f.value:source_type::varchar as source_type
    from prev, lateral flatten(input => prev.fields:fields) f
),
field_diff as (
    select coalesce(c.path, p.path) as path,
           case when p.path is null then 'added'
                when c.path is null then 'removed'
                else 'type_changed' end as change_kind,
           p.type as old_value, c.type as new_value
    from f_cur c
    full outer join f_prev p on c.path = p.path
    where p.path is null or c.path is null or c.type <> p.type or c.source_type <> p.source_type
),
e_cur as (
    select e.key as enum_type, v.value::varchar as val
    from cur, lateral flatten(input => cur.fields:enums) e, lateral flatten(input => e.value) v
),
e_prev as (
    select e.key as enum_type, v.value::varchar as val
    from prev, lateral flatten(input => prev.fields:enums) e, lateral flatten(input => e.value) v
),
enum_diff as (
    select 'enum:' || coalesce(c.enum_type, p.enum_type) as path,
           iff(p.val is null, 'enum_values_added', 'enum_values_removed') as change_kind,
           p.val as old_value, c.val as new_value
    from e_cur c
    full outer join e_prev p on c.enum_type = p.enum_type and c.val = p.val
    where c.val is null or p.val is null
),
all_diff as (
    select * from field_diff
    union all
    select * from enum_diff
)
select
    d.path,
    d.change_kind,
    d.old_value,
    d.new_value,
    m.module_path as consumed_module,
    (d.change_kind in ('removed', 'type_changed', 'enum_values_removed')
        and (m.module_path is not null or d.path like 'enum:%')) as is_breaking,
    (select captured_at from prev) as previous_snapshot_at,
    (select captured_at from cur) as current_snapshot_at
from all_diff d
left join {{ ref('ctgov_consumed_modules') }} m
  on d.path = m.module_path or startswith(d.path, m.module_path || '.')
