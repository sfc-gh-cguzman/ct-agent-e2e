{#-
  Drift guard: the PySpark port (GOLD_STAGE.FACT_STUDY_SPARK) must equal the published dbt fact
  (GOLD.FACT_STUDY_V1) - same nct_id set, same columns and types, null-safe equal values.
  One row per problem; any row fails the test.

  OFF by default. The daily T_DBT_BUILD runs an unselected `dbt build` BEFORE publish, when the
  two tables are legitimately a day apart; failing there would block the publish. Run it after
  T_PUBLISH and the Spark job have both finished:

    dbt test --select tag:spark_parity --vars '{spark_parity: true}'

  Columns are read from the warehouse, so a column added to fact_study_v1 but not to the Spark
  job fails as column_missing_in_spark instead of being silently skipped.
-#}
{{ config(tags=['spark_parity'], enabled=var('spark_parity', false)) }}

{%- set dbt_rel = source('gold', 'fact_study_v1') -%}
{%- set spark_rel = source('gold_stage', 'fact_study_spark') -%}
{%- set dbt_cols, spark_cols = {}, {} -%}
{%- if execute -%}
    {%- for col in adapter.get_columns_in_relation(dbt_rel) -%}{%- do dbt_cols.update({col.name | upper: true}) -%}{%- endfor -%}
    {%- for col in adapter.get_columns_in_relation(spark_rel) -%}{%- do spark_cols.update({col.name | upper: true}) -%}{%- endfor -%}
    {%- if not dbt_cols or not spark_cols -%}
        {{ exceptions.raise_compiler_error("spark parity: " ~ (dbt_rel if not dbt_cols else spark_rel) ~ " not found") }}
    {%- endif -%}
{%- endif -%}
{%- set compare = [] -%}
{%- for c in dbt_cols if c in spark_cols and c != 'NCT_ID' -%}{%- do compare.append(c) -%}{%- endfor -%}

with d as (select * from {{ dbt_rel }}),
s as (select * from {{ spark_rel }})

select
    coalesce(d.nct_id, s.nct_id) as nct_id,
    case when s.nct_id is null then 'missing_in_spark'
         when d.nct_id is null then 'extra_in_spark'
         else 'value_mismatch' end as problem,
    iff(s.nct_id is null or d.nct_id is null, null, array_to_string(array_construct_compact(
        {%- for c in compare %}
        iff(equal_null(d.{{ c }}, s.{{ c }}), null, '{{ c }}'){{ ',' if not loop.last }}
        {%- endfor %}
    ), ', ')) as detail
from d
full outer join s on s.nct_id = d.nct_id
where s.nct_id is null
   or d.nct_id is null
   or not (
        {%- for c in compare %}
        equal_null(d.{{ c }}, s.{{ c }}){{ ' and' if not loop.last }}
        {%- endfor %}
   )

{%- for c in dbt_cols if c not in spark_cols %}
union all select null, 'column_missing_in_spark', '{{ c }}'
{%- endfor %}
-- Type drift: family + NUMBER precision/scale (VARCHAR length is ignored - Spark writes the
-- 128MB max, dbt the 16MB default; Snowflake stores both identically).
{%- set info = "select column_name, data_type || coalesce('(' || numeric_precision || ',' || numeric_scale || ')', '') as t from " %}
union all
select null, 'type_mismatch', d.column_name || ': dbt ' || d.t || ' vs spark ' || s.t
from ({{ info }}{{ dbt_rel.database }}.information_schema.columns
      where table_schema = '{{ dbt_rel.schema | upper }}' and table_name = '{{ dbt_rel.identifier | upper }}') d
join ({{ info }}{{ spark_rel.database }}.information_schema.columns
      where table_schema = '{{ spark_rel.schema | upper }}' and table_name = '{{ spark_rel.identifier | upper }}') s
  on s.column_name = d.column_name
where d.t <> s.t
{%- for c in spark_cols if c not in dbt_cols %}
union all select null, 'extra_column_in_spark', '{{ c }}'
{%- endfor %}
