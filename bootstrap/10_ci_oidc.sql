-- =============================================================================
-- GitHub Actions OIDC service users (Workload Identity Federation). NOT YET APPLIED.
-- Replace <OWNER>/<REPO> with the GitHub repository, review, then run as ACCOUNTADMIN:
--   snow sql -c <conn> --role ACCOUNTADMIN -f bootstrap/10_ci_oidc.sql
--
-- Two users because the OIDC subject must match exactly (no wildcards):
--   SVC_CTG_GH_DEPLOY  pushes to main (deploy.yml, nightly.yml)  -> CTG_PIPELINE_ADMIN
--   SVC_CTG_GH_PR      pull_request events (ci.yml)              -> CTG_CI_PR
-- No passwords, keys or tokens are stored in GitHub; only the account identifier.
-- =============================================================================

USE ROLE ACCOUNTADMIN;

-- PR role: may clone PROD into CTG_PR_<n>, deploy a dbt project there, build, and read the
-- DCM plan. It owns the clones it creates and cannot write to CTG_PROD.
CREATE ROLE IF NOT EXISTS CTG_CI_PR COMMENT = 'GitHub Actions PR checks: PROD clones + DCM plan (read-only)';
GRANT ROLE CTG_CI_PR TO ROLE CTG_PIPELINE_ADMIN;
GRANT CREATE DATABASE ON ACCOUNT TO ROLE CTG_CI_PR;
GRANT USAGE ON WAREHOUSE CTG_TRANSFORM_WH TO ROLE CTG_CI_PR;
GRANT DATABASE ROLE CTG_PROD.ENGINEER TO ROLE CTG_CI_PR;        -- read RAW/SILVER/GOLD/OPS
GRANT USAGE ON DATABASE CTG_ADMIN TO ROLE CTG_CI_PR;
GRANT USAGE ON SCHEMA CTG_ADMIN.PROJECTS TO ROLE CTG_CI_PR;
GRANT USAGE ON DCM PROJECT CTG_ADMIN.PROJECTS.CTG_PIPELINE_PROD TO ROLE CTG_CI_PR;  -- plan only

CREATE USER IF NOT EXISTS SVC_CTG_GH_DEPLOY
  TYPE = SERVICE
  DEFAULT_ROLE = CTG_PIPELINE_ADMIN
  DEFAULT_WAREHOUSE = CTG_TRANSFORM_WH
  COMMENT = 'GitHub Actions deploys (main) for the CT.gov pipeline via OIDC'
  WORKLOAD_IDENTITY = (
    TYPE = OIDC
    ISSUER = 'https://token.actions.githubusercontent.com'
    SUBJECT = 'repo:<OWNER>/<REPO>:ref:refs/heads/main'
  );
GRANT ROLE CTG_PIPELINE_ADMIN TO USER SVC_CTG_GH_DEPLOY;

CREATE USER IF NOT EXISTS SVC_CTG_GH_PR
  TYPE = SERVICE
  DEFAULT_ROLE = CTG_CI_PR
  DEFAULT_WAREHOUSE = CTG_TRANSFORM_WH
  COMMENT = 'GitHub Actions PR checks for the CT.gov pipeline via OIDC'
  WORKLOAD_IDENTITY = (
    TYPE = OIDC
    ISSUER = 'https://token.actions.githubusercontent.com'
    SUBJECT = 'repo:<OWNER>/<REPO>:pull_request'
  );
GRANT ROLE CTG_CI_PR TO USER SVC_CTG_GH_PR;

-- If the account restricts inbound IPs, allow GitHub-hosted runners for these users only:
-- CREATE NETWORK POLICY CTG_GITHUB_ACTIONS ALLOWED_NETWORK_RULE_LIST = ('SNOWFLAKE.NETWORK_SECURITY.GITHUBACTIONS_GLOBAL');
-- ALTER USER SVC_CTG_GH_DEPLOY SET NETWORK_POLICY = CTG_GITHUB_ACTIONS;
-- ALTER USER SVC_CTG_GH_PR SET NETWORK_POLICY = CTG_GITHUB_ACTIONS;
