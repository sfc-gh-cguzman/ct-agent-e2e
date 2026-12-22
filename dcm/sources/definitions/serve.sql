-- Serving layer: semantic view for Cortex Analyst / agents. The Cortex Search service
-- (not DEFINE-able) is created in post_deploy.sql.

DEFINE SEMANTIC VIEW {{db}}.GOLD.CTG_STUDIES_SV
  TABLES (
    study AS {{db}}.GOLD.FACT_STUDY_V1
      PRIMARY KEY (NCT_ID)
      WITH SYNONYMS = ('trial', 'clinical trial', 'clinical study', 'study')
      COMMENT = 'One row per ClinicalTrials.gov study',
    study_sponsor AS {{db}}.GOLD.BRIDGE_STUDY_SPONSOR
      UNIQUE (NCT_ID, SPONSOR_KEY, SPONSOR_ROLE)
      COMMENT = 'Study to sponsor/collaborator',
    sponsor AS {{db}}.GOLD.DIM_SPONSOR
      PRIMARY KEY (SPONSOR_KEY)
      WITH SYNONYMS = ('company', 'organization', 'collaborator')
      COMMENT = 'Sponsors and collaborators',
    study_condition AS {{db}}.GOLD.BRIDGE_STUDY_CONDITION
      UNIQUE (NCT_ID, CONDITION_KEY)
      COMMENT = 'Study to MeSH condition (direct and ancestor terms)',
    condition AS {{db}}.GOLD.DIM_CONDITION
      PRIMARY KEY (CONDITION_KEY)
      WITH SYNONYMS = ('disease', 'indication', 'therapeutic area')
      COMMENT = 'MeSH condition descriptors'
  )
  RELATIONSHIPS (
    study_sponsor_to_study AS study_sponsor (NCT_ID) REFERENCES study,
    study_sponsor_to_sponsor AS study_sponsor (SPONSOR_KEY) REFERENCES sponsor,
    study_condition_to_study AS study_condition (NCT_ID) REFERENCES study,
    study_condition_to_condition AS study_condition (CONDITION_KEY) REFERENCES condition
  )
  FACTS (
    study.enrollment_fact AS study.ENROLLMENT
      COMMENT = 'Planned (ESTIMATED) or actual (ACTUAL) enrollment',
    study.months_to_report_fact AS study.MONTHS_TO_REPORT_RESULTS,
    study.sites_fact AS study.NUMBER_OF_SITES,
    study.results_flag AS IFF(study.HAS_RESULTS, 1, 0)
  )
  DIMENSIONS (
    study.nct_id AS study.NCT_ID WITH SYNONYMS = ('NCT number', 'trial id', 'registry id'),
    study.title AS study.BRIEF_TITLE WITH SYNONYMS = ('trial name', 'study name'),
    study.overall_status AS study.OVERALL_STATUS
      WITH SYNONYMS = ('status', 'recruitment status')
      COMMENT = 'RECRUITING, COMPLETED, TERMINATED, ... (CT.gov enum, uppercase)',
    study.status_group AS study.STATUS_GROUP COMMENT = 'Active / Completed / Stopped / Expanded access / Unknown',
    study.phase AS study.PHASE COMMENT = 'PHASE1, PHASE2, PHASE1/PHASE2, ..., NA for device/behavioral; NULL for observational',
    study.phase_group AS study.PHASE_GROUP,
    study.study_type AS study.STUDY_TYPE COMMENT = 'INTERVENTIONAL, OBSERVATIONAL, EXPANDED_ACCESS',
    study.primary_purpose AS study.PRIMARY_PURPOSE,
    study.lead_sponsor AS study.LEAD_SPONSOR_NAME WITH SYNONYMS = ('sponsor', 'lead sponsor', 'company'),
    study.lead_sponsor_class AS study.LEAD_SPONSOR_CLASS COMMENT = 'INDUSTRY, NIH, OTHER, OTHER_GOV, FED, NETWORK, ...',
    study.start_date AS study.START_DATE,
    study.start_year AS study.START_YEAR,
    study.completion_date AS study.COMPLETION_DATE,
    study.last_update_posted_date AS study.LAST_UPDATE_POSTED_DATE,
    study.has_results AS study.HAS_RESULTS WITH SYNONYMS = ('results posted', 'reported results'),
    study.has_us_site AS study.HAS_US_SITE,
    study.countries AS study.COUNTRIES COMMENT = 'Semicolon-separated list of site countries',
    study.intervention_types AS study.INTERVENTION_TYPES COMMENT = 'Pipe-separated, e.g. DEVICE|PROCEDURE',
    study.is_fda_regulated_device AS study.IS_FDA_REGULATED_DEVICE,
    study.study_url AS study.STUDY_URL,
    sponsor.sponsor_name AS sponsor.SPONSOR_NAME WITH SYNONYMS = ('any sponsor', 'collaborator name'),
    sponsor.agency_class AS sponsor.AGENCY_CLASS,
    study_sponsor.sponsor_role AS study_sponsor.SPONSOR_ROLE COMMENT = 'lead or collaborator',
    condition.condition AS condition.MESH_TERM WITH SYNONYMS = ('disease', 'condition', 'indication'),
    study_condition.is_direct_condition AS study_condition.IS_DIRECT
      COMMENT = 'TRUE = study lists this MeSH term directly; FALSE = ancestor term'
  )
  METRICS (
    study.study_count AS COUNT(study.NCT_ID) WITH SYNONYMS = ('number of trials', 'trial count', 'how many studies'),
    study.total_enrollment AS SUM(study.enrollment_fact) WITH SYNONYMS = ('patients enrolled', 'total participants'),
    study.avg_enrollment AS AVG(study.enrollment_fact),
    study.results_reporting_rate AS AVG(study.results_flag) COMMENT = 'Share of studies with posted results (0-1)',
    study.median_months_to_report AS MEDIAN(study.months_to_report_fact),
    study.avg_sites AS AVG(study.sites_fact)
  )
  COMMENT = 'ClinicalTrials.gov studies (CT.gov v2 API, refreshed daily) with sponsors and MeSH conditions'
  AI_SQL_GENERATION 'Count studies with COUNT(DISTINCT study.NCT_ID) whenever joining through sponsors or conditions (bridges are many-to-many). For sponsor questions, prefer study.lead_sponsor unless the user asks about collaborators. Status, phase and study type values are uppercase CT.gov enums (e.g. RECRUITING, PHASE3, INTERVENTIONAL). Use condition.condition with ILIKE for disease questions.';

GRANT SELECT ON SEMANTIC VIEW {{db}}.GOLD.CTG_STUDIES_SV TO DATABASE ROLE {{db}}.READER;
