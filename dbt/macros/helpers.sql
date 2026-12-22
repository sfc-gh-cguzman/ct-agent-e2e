{#- Use the configured custom schema verbatim (SILVER_STAGE, GOLD_STAGE, OPS, GOLD),
    not dbt's default <target_schema>_<custom>. -#}
{% macro generate_schema_name(custom_schema_name, node) -%}
    {{ (custom_schema_name or target.schema) | trim | upper }}
{%- endmacro %}


{#- CT.gov dates are 'YYYY-MM-DD' or 'YYYY-MM' (month precision). Like AACT, a month-precision
    date resolves to the LAST day of the month (AACT convention); the raw text stays in *_month_year. -#}
{% macro ctg_date(expr) -%}
    IFF(LENGTH({{ expr }}::VARCHAR) = 7,
        LAST_DAY(TRY_TO_DATE({{ expr }}::VARCHAR || '-01')),
        TRY_TO_DATE({{ expr }}::VARCHAR))
{%- endmacro %}


{#- Deterministic surrogate key. AACT's serial ids are not reproducible from the API;
    HASH() over the natural path is stable across rebuilds and replays. -#}
{% macro sid() -%}
    HASH({{ varargs | join(', ') }})
{%- endmacro %}


{#- Result group key, shared by result_groups.id and every child's result_group_id. -#}
{% macro rg_id(nct_id, result_type, outcome_idx, group_code) -%}
    HASH({{ nct_id }}, 'result_group', {{ result_type }}, {{ outcome_idx }}, {{ group_code }}::VARCHAR)
{%- endmacro %}


{#- '18 Years' -> 18 ; '6 Months' -> 6 -#}
{% macro age_num(expr) -%}
    TRY_TO_NUMBER(SPLIT_PART({{ expr }}::VARCHAR, ' ', 1))
{%- endmacro %}

{% macro age_unit(expr) -%}
    LOWER(NULLIF(SPLIT_PART({{ expr }}::VARCHAR, ' ', 2), ''))
{%- endmacro %}


{#- First numeric token of a free-text measurement value ('12.5', '<0.001', 'NA'). -#}
{% macro to_num(expr) -%}
    TRY_TO_DOUBLE(REGEXP_SUBSTR({{ expr }}::VARCHAR, '-?[0-9]+(\\.[0-9]+)?'))
{%- endmacro %}


{#- p-value modifier ('<', '>', '<=', '=') and value. -#}
{% macro p_modifier(expr) -%}
    NULLIF(REGEXP_SUBSTR({{ expr }}::VARCHAR, '^\\s*([<>]=?|=)', 1, 1, 'e'), '')
{%- endmacro %}


{#- ------------------------------ GOLD keys ------------------------------ -#}

{% macro norm(expr) -%}
    REGEXP_REPLACE(LOWER(TRIM({{ expr }})), '\\s+', ' ')
{%- endmacro %}

{% macro sponsor_key(name) -%}
    HASH('sponsor', {{ norm(name) }})
{%- endmacro %}

{% macro site_key(name, city, state, country) -%}
    HASH('site', COALESCE({{ norm(name) }}, ''), COALESCE({{ norm(city) }}, ''), COALESCE({{ norm(state) }}, ''), COALESCE({{ norm(country) }}, ''))
{%- endmacro %}

{% macro status_group(expr) -%}
    CASE
        WHEN {{ expr }} IN ('RECRUITING', 'NOT_YET_RECRUITING', 'ENROLLING_BY_INVITATION', 'ACTIVE_NOT_RECRUITING') THEN 'Active'
        WHEN {{ expr }} = 'COMPLETED' THEN 'Completed'
        WHEN {{ expr }} IN ('TERMINATED', 'WITHDRAWN', 'SUSPENDED') THEN 'Stopped'
        WHEN {{ expr }} IN ('AVAILABLE', 'NO_LONGER_AVAILABLE', 'TEMPORARILY_NOT_AVAILABLE', 'APPROVED_FOR_MARKETING', 'WITHHELD') THEN 'Expanded access'
        ELSE 'Unknown'
    END
{%- endmacro %}

{% macro phase_group(expr) -%}
    CASE
        WHEN {{ expr }} IS NULL THEN 'Not applicable (observational)'
        WHEN {{ expr }} = 'NA' THEN 'Not applicable (device/behavioral)'
        WHEN {{ expr }} IN ('EARLY_PHASE1', 'PHASE1', 'PHASE1/PHASE2') THEN 'Early (Ph 0-1/2)'
        WHEN {{ expr }} IN ('PHASE2', 'PHASE2/PHASE3') THEN 'Mid (Ph 2-2/3)'
        WHEN {{ expr }} = 'PHASE3' THEN 'Late (Ph 3)'
        WHEN {{ expr }} = 'PHASE4' THEN 'Post-market (Ph 4)'
        ELSE 'Other'
    END
{%- endmacro %}

{#- Convert (number, unit) eligibility ages to years. -#}
{% macro age_years(num, unit) -%}
    CASE
        WHEN {{ unit }} LIKE 'year%' THEN {{ num }}
        WHEN {{ unit }} LIKE 'month%' THEN {{ num }} / 12
        WHEN {{ unit }} LIKE 'week%' THEN {{ num }} / 52.1775
        WHEN {{ unit }} LIKE 'day%' THEN {{ num }} / 365.25
        WHEN {{ unit }} LIKE 'hour%' THEN {{ num }} / 8766
        WHEN {{ unit }} LIKE 'minute%' THEN {{ num }} / 525960
    END::FLOAT
{%- endmacro %}
