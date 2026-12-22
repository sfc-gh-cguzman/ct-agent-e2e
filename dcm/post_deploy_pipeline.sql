-- Companion script (no Jinja: snow -D variables). Objects DCM cannot DEFINE that are owned by
-- the pipeline role. Run after `snow dcm deploy` and after the first publish:
--   snow sql -c <conn> -f dcm/post_deploy_pipeline.sql -D db=<db> -D role=<owner> -D transform_wh=<wh>
--   PROD: -D db=CTG_PROD -D role=CTG_PIPELINE_ADMIN -D transform_wh=CTG_TRANSFORM_WH
-- Idempotent (IF NOT EXISTS). Changing the definition = CREATE OR REPLACE by hand, which
-- re-embeds the whole corpus (~287M tokens) - see docs/RUNBOOK.md.

USE ROLE <% role %>;

-- Hybrid (vector + keyword) search over one document per study. This is the Cortex Knowledge
-- Extension shared on the Marketplace listing, so it lives in SHARE with the other consumer
-- objects; the corpus table stays in GOLD (a search service is self-contained - consumers never
-- see GOLD). PRIMARY KEY enables the optimized incremental refresh: the daily publish
-- deletes/re-inserts only changed studies, so only those are re-embedded. Source table has
-- CHANGE_TRACKING = TRUE (DCM). SOURCE_URL is the citation link CKE clients surface.
CREATE CORTEX SEARCH SERVICE IF NOT EXISTS <% db %>.SHARE.CTG_STUDY_SEARCH
  ON doc_text
  PRIMARY KEY (nct_id)
  ATTRIBUTES overall_status, status_group, phase, phase_group, study_type, lead_sponsor_name,
             lead_sponsor_class, start_year, countries, intervention_types, has_results
  WAREHOUSE = <% transform_wh %>
  TARGET_LAG = '1 day'
  EMBEDDING_MODEL = 'snowflake-arctic-embed-m-v1.5'
  -- No AUTO_SUSPEND: this is a live Marketplace CKE. Auto-suspend made the first consumer query
  -- after 30 idle minutes wait minutes for resume (consumers saw "suspended"); listing replicas
  -- inherit the source serving state. Serving stays on; to pause, SUSPEND SERVING by hand.
  COMMENT = 'ClinicalTrials.gov study search (title, acronym, conditions, interventions, sponsor, summary, eligibility), refreshed daily. Join results to SHARE.STUDIES on NCT_ID.'
AS (
  SELECT nct_id, title, doc_text, overall_status, status_group, phase, phase_group, study_type,
         lead_sponsor_name, lead_sponsor_class, start_year, countries, intervention_types, has_results,
         study_url AS source_url, last_update_posted_date
  FROM <% db %>.GOLD.STUDY_SEARCH_DOCS
);

GRANT USAGE ON CORTEX SEARCH SERVICE <% db %>.SHARE.CTG_STUDY_SEARCH TO DATABASE ROLE <% db %>.READER;
