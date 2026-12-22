{#- Corpus for the Cortex Search service SHARE.CTG_STUDY_SEARCH (the Marketplace CKE). One
    document per study; attribute columns are filterable in search. The acronym sits next to the
    title because famous trials are searched by it (SPRINT, KEYNOTE-189). Eligibility criteria are
    truncated so the embedded prefix stays dominated by title/summary/conditions. -#}
with f as (select * from {{ ref('fact_study', v=1) }}),
bs as (select nct_id, description from {{ ref('brief_summaries') }}),
el as (select nct_id, criteria from {{ ref('eligibilities') }}),
iv as (
    select nct_id, listagg(distinct intervention_type || ': ' || name, '; ') within group (order by intervention_type || ': ' || name) as txt
    from {{ ref('interventions') }} group by 1
),
kw as (
    select nct_id, listagg(distinct name, ', ') within group (order by name) as txt from {{ ref('keywords') }} group by 1
)
select
    f.nct_id,
    f.brief_title as title,
    array_to_string(array_construct_compact(
        f.brief_title,
        'Acronym: ' || f.acronym,
        nullif(f.official_title, f.brief_title),
        'Conditions: ' || coalesce(f.conditions, ''),
        'Interventions: ' || coalesce(iv.txt, ''),
        'Keywords: ' || coalesce(kw.txt, ''),
        'Sponsor: ' || coalesce(f.lead_sponsor_name, ''),
        'Status: ' || coalesce(f.overall_status, '') || '; Phase: ' || coalesce(f.phase, '') || '; Type: ' || coalesce(f.study_type, ''),
        coalesce(bs.description, ''),
        'Eligibility: ' || left(coalesce(el.criteria, ''), 2000)
    ), '\n') as doc_text,
    f.overall_status,
    f.status_group,
    f.phase,
    f.phase_group,
    f.study_type,
    f.lead_sponsor_name,
    f.lead_sponsor_class,
    f.start_year,
    f.countries,
    f.intervention_types,
    f.has_results,
    f.study_url,
    f.last_update_posted_date
from f
left join bs on bs.nct_id = f.nct_id
left join el on el.nct_id = f.nct_id
left join iv on iv.nct_id = f.nct_id
left join kw on kw.nct_id = f.nct_id
