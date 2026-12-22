-- =============================================================================
-- Account bootstrap for the ClinicalTrials.gov v2 pipeline.
-- Run once per account as ACCOUNTADMIN. Idempotent.
--
--   snow sql -c <conn> --role ACCOUNTADMIN -f bootstrap/00_account_bootstrap.sql
--
-- Holds only what DCM cannot manage: ON ACCOUNT privileges, the external access
-- integration (DEFINE EAI needs early-access flags), the email notification
-- integration, and the admin database that hosts the DCM project object.
-- Everything else lives in dcm/.
-- =============================================================================

USE ROLE ACCOUNTADMIN;

-- Owner role for every object in the pipeline (DCM project_owner, task owner).
CREATE ROLE IF NOT EXISTS CTG_PIPELINE_ADMIN
  COMMENT = 'Owns and runs the ClinicalTrials.gov v2 pipeline (DCM, tasks, dbt, code bundle)';
GRANT ROLE CTG_PIPELINE_ADMIN TO ROLE SYSADMIN;

GRANT CREATE DATABASE, CREATE WAREHOUSE, CREATE ROLE ON ACCOUNT TO ROLE CTG_PIPELINE_ADMIN;
GRANT EXECUTE TASK, EXECUTE MANAGED TASK, EXECUTE ALERT ON ACCOUNT TO ROLE CTG_PIPELINE_ADMIN;
GRANT EXECUTE DATA METRIC FUNCTION ON ACCOUNT TO ROLE CTG_PIPELINE_ADMIN;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE CTG_PIPELINE_ADMIN;
GRANT DATABASE ROLE SNOWFLAKE.DATA_METRIC_USER TO ROLE CTG_PIPELINE_ADMIN;
-- Cost + task-history views in OPS read ACCOUNT_USAGE.
GRANT IMPORTED PRIVILEGES ON DATABASE SNOWFLAKE TO ROLE CTG_PIPELINE_ADMIN;
-- DQ alert reads SNOWFLAKE.LOCAL.DATA_QUALITY_MONITORING_EXPECTATION_STATUS.
GRANT APPLICATION ROLE SNOWFLAKE.DATA_QUALITY_MONITORING_VIEWER TO ROLE CTG_PIPELINE_ADMIN;

-- Admin database: hosts DCM project objects and the egress network rule.
CREATE DATABASE IF NOT EXISTS CTG_ADMIN COMMENT = 'Control plane for the CT.gov v2 pipeline';
CREATE SCHEMA IF NOT EXISTS CTG_ADMIN.PROJECTS COMMENT = 'DCM project objects';
CREATE SCHEMA IF NOT EXISTS CTG_ADMIN.NET COMMENT = 'Network rules for external access';
GRANT OWNERSHIP ON DATABASE CTG_ADMIN TO ROLE CTG_PIPELINE_ADMIN COPY CURRENT GRANTS;
GRANT OWNERSHIP ON SCHEMA CTG_ADMIN.PROJECTS TO ROLE CTG_PIPELINE_ADMIN COPY CURRENT GRANTS;
GRANT OWNERSHIP ON SCHEMA CTG_ADMIN.NET TO ROLE CTG_PIPELINE_ADMIN COPY CURRENT GRANTS;

-- Egress: clinicaltrials.gov only. No secret needed (API is keyless).
CREATE NETWORK RULE IF NOT EXISTS CTG_ADMIN.NET.CTGOV_API_EGRESS
  TYPE = HOST_PORT
  MODE = EGRESS
  VALUE_LIST = ('clinicaltrials.gov:443')
  COMMENT = 'ClinicalTrials.gov v2 API';

CREATE EXTERNAL ACCESS INTEGRATION IF NOT EXISTS CTG_CTGOV_EAI
  ALLOWED_NETWORK_RULES = (CTG_ADMIN.NET.CTGOV_API_EGRESS)
  ENABLED = TRUE
  COMMENT = 'Egress for CTG_INGEST code bundle';
GRANT USAGE ON INTEGRATION CTG_CTGOV_EAI TO ROLE CTG_PIPELINE_ADMIN;

-- Email notifications for SLO alerts, task errors, DQ expectations, budget.
CREATE NOTIFICATION INTEGRATION IF NOT EXISTS CTG_EMAIL_INT
  TYPE = EMAIL
  ENABLED = TRUE
  ALLOWED_RECIPIENTS = ('alerts@example.com')
  COMMENT = 'CT.gov pipeline notifications';
GRANT USAGE ON INTEGRATION CTG_EMAIL_INT TO ROLE CTG_PIPELINE_ADMIN;
-- Budget (dcm/post_deploy.sql runs as CTG_PIPELINE_ADMIN): create + email as the SNOWFLAKE app.
GRANT DATABASE ROLE SNOWFLAKE.BUDGET_CREATOR TO ROLE CTG_PIPELINE_ADMIN;
GRANT USAGE ON INTEGRATION CTG_EMAIL_INT TO APPLICATION SNOWFLAKE;

-- DCM project object. The project defines CTG_PROD (it cannot define its own parent).
USE ROLE CTG_PIPELINE_ADMIN;
CREATE DCM PROJECT IF NOT EXISTS CTG_ADMIN.PROJECTS.CTG_PIPELINE_PROD
  COMMENT = 'CT.gov v2 pipeline - PROD';
