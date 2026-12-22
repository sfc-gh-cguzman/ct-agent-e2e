-- Consumer contract for the Marketplace listing (Cortex Knowledge Extension + data share).
-- Everything a consumer can see lives in SHARE; the listing's share grants only this schema.
-- View names and columns here are the public API - GOLD can be refactored (e.g. FACT_STUDY v2)
-- by repointing these views without changing the listing. All views join on NCT_ID, which is
-- also returned by the SHARE.CTG_STUDY_SEARCH service (created in post_deploy_pipeline.sql).
-- Omitted on purpose: surrogate keys and version hashes.

DEFINE SECURE VIEW {{db}}.SHARE.STUDIES
    COMMENT = 'One row per ClinicalTrials.gov study (all registered studies, refreshed daily). Key: NCT_ID.'
AS
WITH cond AS (
    SELECT b.nct_id,
           ARRAY_AGG(DISTINCT d.mesh_term)     WITHIN GROUP (ORDER BY d.mesh_term)     AS condition_mesh_terms,
           ARRAY_AGG(DISTINCT d.condition_key) WITHIN GROUP (ORDER BY d.condition_key) AS condition_mesh_ids
    FROM {{db}}.GOLD.BRIDGE_STUDY_CONDITION b
    JOIN {{db}}.GOLD.DIM_CONDITION d USING (condition_key)
    WHERE b.is_direct
    GROUP BY 1
),
intv AS (
    SELECT b.nct_id,
           ARRAY_AGG(DISTINCT d.mesh_term) WITHIN GROUP (ORDER BY d.mesh_term) AS intervention_mesh_terms
    FROM {{db}}.GOLD.BRIDGE_STUDY_INTERVENTION b
    JOIN {{db}}.GOLD.DIM_INTERVENTION d USING (intervention_key)
    WHERE b.is_direct
    GROUP BY 1
),
collab AS (
    SELECT b.nct_id,
           ARRAY_AGG(DISTINCT s.sponsor_name) WITHIN GROUP (ORDER BY s.sponsor_name) AS collaborator_names
    FROM {{db}}.GOLD.BRIDGE_STUDY_SPONSOR b
    JOIN {{db}}.GOLD.DIM_SPONSOR s USING (sponsor_key)
    WHERE b.sponsor_role = 'collaborator'
    GROUP BY 1
)
SELECT
    f.nct_id, f.study_url,
    f.brief_title, f.official_title, f.acronym,
    f.study_type, f.overall_status, f.status_group, f.phase, f.phase_group,
    f.primary_purpose, f.allocation, f.intervention_model, f.masking,
    f.enrollment, f.enrollment_type,
    f.start_date, f.start_year, f.primary_completion_date, f.completion_date,
    f.study_first_posted_date, f.results_first_posted_date, f.last_update_posted_date,
    f.has_results, f.months_to_report_results, f.duration_months,
    f.lead_sponsor_name, f.lead_sponsor_class, f.number_of_collaborators, c.collaborator_names,
    f.number_of_sites, f.number_of_countries, f.countries, f.has_us_site,
    f.is_fda_regulated_drug, f.is_fda_regulated_device, f.is_unapproved_device, f.has_dmc,
    f.gender, f.healthy_volunteers, f.minimum_age_years, f.maximum_age_years,
    f.number_of_conditions, f.conditions, cd.condition_mesh_terms, cd.condition_mesh_ids,
    f.intervention_types, iv.intervention_mesh_terms,
    f.source_loaded_at AS data_as_of
FROM {{db}}.GOLD.FACT_STUDY_V1 f
LEFT JOIN cond cd USING (nct_id)
LEFT JOIN intv iv USING (nct_id)
LEFT JOIN collab c USING (nct_id);

DEFINE SECURE VIEW {{db}}.SHARE.STUDY_SITES
    COMMENT = 'One row per study x site (facility) with location and site recruitment status. Use for geography and site-level questions.'
AS
SELECT b.nct_id, s.site_name, s.city, s.state, s.country, s.latitude, s.longitude,
       b.recruitment_status
FROM {{db}}.GOLD.BRIDGE_STUDY_SITE b
JOIN {{db}}.GOLD.DIM_SITE s USING (site_key);

DEFINE SECURE VIEW {{db}}.SHARE.STUDY_CONDITIONS
    COMMENT = 'One row per study x MeSH condition, including ancestor terms (IS_DIRECT = FALSE) so broad disease areas match narrower trials.'
AS
SELECT b.nct_id, d.condition_key AS mesh_id, d.mesh_term, b.is_direct
FROM {{db}}.GOLD.BRIDGE_STUDY_CONDITION b
JOIN {{db}}.GOLD.DIM_CONDITION d USING (condition_key);

DEFINE SECURE VIEW {{db}}.SHARE.STUDY_SPONSORS
    COMMENT = 'One row per study x organization x role (lead / collaborator). An organization can hold both roles on one study - count studies with COUNT(DISTINCT NCT_ID).'
AS
SELECT b.nct_id, s.sponsor_name, s.agency_class, b.sponsor_role
FROM {{db}}.GOLD.BRIDGE_STUDY_SPONSOR b
JOIN {{db}}.GOLD.DIM_SPONSOR s USING (sponsor_key);

-- Full CT.gov record for consumers who need fields the modeled views don't carry (results
-- detail, eligibility text, arm/outcome structure, IPD sharing). Latest version per study from
-- RAW. Personal data removed: central contacts, overall officials, site contacts, the results
-- point of contact, responsible-party investigator name/title, and email addresses in free text
-- (5,983 studies on 2026-10-16). Addresses contain no quotes or backslashes, so the regex over
-- the serialized JSON cannot break it. RAW updates at ingest, so for the minutes between ingest
-- and publish a study can be newer here than in SHARE.STUDIES.
DEFINE SECURE VIEW {{db}}.SHARE.STUDY_PAYLOAD
    COMMENT = 'Full ClinicalTrials.gov v2 API study record (latest version) as VARIANT, one row per NCT_ID. Personal contact details removed. Follows the CT.gov API schema (https://clinicaltrials.gov/data-api/about-api/study-data-structure), which can change without notice. Join to SHARE.STUDIES on NCT_ID.'
AS
SELECT
    nct_id,
    PARSE_JSON(REGEXP_REPLACE(TO_JSON(
        OBJECT_INSERT(
            OBJECT_INSERT(payload, 'protocolSection',
                OBJECT_INSERT(
                    OBJECT_INSERT(payload:protocolSection, 'contactsLocationsModule',
                        OBJECT_INSERT(
                            OBJECT_DELETE(payload:protocolSection.contactsLocationsModule,
                                          'centralContacts', 'overallOfficials'),
                            'locations',
                            TRANSFORM(payload:protocolSection.contactsLocationsModule.locations::ARRAY,
                                      l OBJECT -> OBJECT_DELETE(l, 'contacts')),
                            TRUE),
                        TRUE),
                    'sponsorCollaboratorsModule',
                    OBJECT_INSERT(payload:protocolSection.sponsorCollaboratorsModule, 'responsibleParty',
                        OBJECT_DELETE(payload:protocolSection.sponsorCollaboratorsModule.responsibleParty,
                                      'investigatorFullName', 'investigatorTitle', 'oldNameTitle'),
                        TRUE),
                    TRUE),
                TRUE),
            'resultsSection',
            OBJECT_INSERT(payload:resultsSection, 'moreInfoModule',
                OBJECT_DELETE(payload:resultsSection.moreInfoModule, 'pointOfContact'),
                TRUE),
            TRUE)),
        '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}', '[email removed]')) AS payload,
    last_update_post_date,
    loaded_at
FROM {{db}}.RAW.STUDY_CURRENT
WHERE NOT is_deleted;

-- Consumer semantic view (Cortex Analyst / agents) over the SHARE views only (the internal
-- GOLD.CTG_STUDIES_SV is the same model over GOLD tables and is not shared).
DEFINE SEMANTIC VIEW {{db}}.SHARE.CTG_STUDIES_SV
  TABLES (
    study AS {{db}}.SHARE.STUDIES
      PRIMARY KEY (NCT_ID)
      WITH SYNONYMS = ('trial', 'clinical trial', 'clinical study', 'study')
      COMMENT = 'One row per ClinicalTrials.gov study',
    study_sponsor AS {{db}}.SHARE.STUDY_SPONSORS
      UNIQUE (NCT_ID, SPONSOR_NAME, SPONSOR_ROLE)
      WITH SYNONYMS = ('company', 'organization', 'collaborator')
      COMMENT = 'Study to sponsor/collaborator organization',
    study_condition AS {{db}}.SHARE.STUDY_CONDITIONS
      UNIQUE (NCT_ID, MESH_ID)
      WITH SYNONYMS = ('disease', 'indication', 'therapeutic area')
      COMMENT = 'Study to MeSH condition (direct and ancestor terms)',
    study_site AS {{db}}.SHARE.STUDY_SITES
      WITH SYNONYMS = ('site', 'facility', 'location', 'hospital')
      COMMENT = 'Study to site/facility with location'
  )
  RELATIONSHIPS (
    study_sponsor_to_study AS study_sponsor (NCT_ID) REFERENCES study,
    study_condition_to_study AS study_condition (NCT_ID) REFERENCES study,
    study_site_to_study AS study_site (NCT_ID) REFERENCES study
  )
  FACTS (
    study.enrollment_fact AS study.ENROLLMENT
      COMMENT = 'Planned (ESTIMATED) or actual (ACTUAL) enrollment',
    study.months_to_report_fact AS study.MONTHS_TO_REPORT_RESULTS,
    study.duration_fact AS study.DURATION_MONTHS,
    study.sites_fact AS study.NUMBER_OF_SITES,
    study.results_flag AS IFF(study.HAS_RESULTS, 1, 0)
  )
  DIMENSIONS (
    study.nct_id AS study.NCT_ID WITH SYNONYMS = ('NCT number', 'trial id', 'registry id'),
    study.title AS study.BRIEF_TITLE WITH SYNONYMS = ('trial name', 'study name'),
    study.acronym AS study.ACRONYM WITH SYNONYMS = ('short name', 'trial acronym'),
    study.overall_status AS study.OVERALL_STATUS
      WITH SYNONYMS = ('status', 'recruitment status')
      COMMENT = 'RECRUITING, COMPLETED, TERMINATED, ... (CT.gov enum, uppercase)',
    study.status_group AS study.STATUS_GROUP COMMENT = 'Active / Completed / Stopped / Expanded access / Unknown',
    study.phase AS study.PHASE COMMENT = 'PHASE1, PHASE2, PHASE1/PHASE2, ..., NA for device/behavioral; NULL for observational',
    study.phase_group AS study.PHASE_GROUP,
    study.study_type AS study.STUDY_TYPE COMMENT = 'INTERVENTIONAL, OBSERVATIONAL, EXPANDED_ACCESS',
    study.primary_purpose AS study.PRIMARY_PURPOSE,
    study.allocation AS study.ALLOCATION,
    study.masking AS study.MASKING,
    study.lead_sponsor AS study.LEAD_SPONSOR_NAME WITH SYNONYMS = ('sponsor', 'lead sponsor', 'company'),
    study.lead_sponsor_class AS study.LEAD_SPONSOR_CLASS COMMENT = 'INDUSTRY, NIH, OTHER, OTHER_GOV, FED, NETWORK, ...',
    study.start_date AS study.START_DATE,
    study.start_year AS study.START_YEAR,
    study.primary_completion_date AS study.PRIMARY_COMPLETION_DATE,
    study.completion_date AS study.COMPLETION_DATE,
    study.last_update_posted_date AS study.LAST_UPDATE_POSTED_DATE,
    study.has_results AS study.HAS_RESULTS WITH SYNONYMS = ('results posted', 'reported results'),
    study.has_us_site AS study.HAS_US_SITE,
    study.countries AS study.COUNTRIES COMMENT = 'Semicolon-separated list of site countries',
    study.intervention_types AS study.INTERVENTION_TYPES COMMENT = 'Pipe-separated, e.g. DEVICE|PROCEDURE',
    study.is_fda_regulated_drug AS study.IS_FDA_REGULATED_DRUG,
    study.is_fda_regulated_device AS study.IS_FDA_REGULATED_DEVICE,
    study.gender AS study.GENDER,
    study.healthy_volunteers AS study.HEALTHY_VOLUNTEERS,
    study.minimum_age_years AS study.MINIMUM_AGE_YEARS,
    study.maximum_age_years AS study.MAXIMUM_AGE_YEARS,
    study.study_url AS study.STUDY_URL,
    study_sponsor.sponsor_name AS study_sponsor.SPONSOR_NAME WITH SYNONYMS = ('any sponsor', 'collaborator name'),
    study_sponsor.agency_class AS study_sponsor.AGENCY_CLASS,
    study_sponsor.sponsor_role AS study_sponsor.SPONSOR_ROLE COMMENT = 'lead or collaborator',
    study_condition.condition AS study_condition.MESH_TERM WITH SYNONYMS = ('disease', 'condition', 'indication'),
    study_condition.is_direct_condition AS study_condition.IS_DIRECT
      COMMENT = 'TRUE = study lists this MeSH term directly; FALSE = ancestor term',
    study_site.site_name AS study_site.SITE_NAME,
    study_site.city AS study_site.CITY,
    study_site.state AS study_site.STATE,
    study_site.country AS study_site.COUNTRY,
    study_site.site_recruitment_status AS study_site.RECRUITMENT_STATUS
  )
  METRICS (
    study.study_count AS COUNT(study.NCT_ID) WITH SYNONYMS = ('number of trials', 'trial count', 'how many studies'),
    study.total_enrollment AS SUM(study.enrollment_fact) WITH SYNONYMS = ('patients enrolled', 'total participants'),
    study.avg_enrollment AS AVG(study.enrollment_fact),
    study.results_reporting_rate AS AVG(study.results_flag) COMMENT = 'Share of studies with posted results (0-1)',
    study.median_months_to_report AS MEDIAN(study.months_to_report_fact),
    study.median_duration_months AS MEDIAN(study.duration_fact),
    study.avg_sites AS AVG(study.sites_fact)
  )
  COMMENT = 'ClinicalTrials.gov registry (all studies, CT.gov v2 API, refreshed daily) with sponsors, MeSH conditions and sites'
  AI_SQL_GENERATION 'Count studies with COUNT(DISTINCT study.NCT_ID) whenever joining through sponsors, conditions or sites (these are many-to-many). For sponsor questions, prefer study.lead_sponsor unless the user asks about collaborators. Status, phase and study type values are uppercase CT.gov enums (e.g. RECRUITING, PHASE3, INTERVENTIONAL). Use study_condition.condition with ILIKE for disease questions; include ancestor terms (is_direct_condition = FALSE) for broad disease areas. Use study_site for city/state/country-level questions and study.countries for quick country filters.';

-- Internal consumers (CTG_READER) get the same contract the listing does.
GRANT USAGE ON SCHEMA {{db}}.SHARE TO DATABASE ROLE {{db}}.READER;
GRANT SELECT ON ALL VIEWS IN SCHEMA {{db}}.SHARE TO DATABASE ROLE {{db}}.READER;
GRANT SELECT ON SEMANTIC VIEW {{db}}.SHARE.CTG_STUDIES_SV TO DATABASE ROLE {{db}}.READER;
