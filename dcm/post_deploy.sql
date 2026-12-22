-- Companion script: runs after `snow dcm deploy`. No Jinja (DCM rule): snow -D variables.
--   snow sql -c <conn> -f dcm/post_deploy.sql -D db=<db> -D role=<owner> -D email_int=<int>
--   PROD: -D db=CTG_PROD -D role=CTG_PIPELINE_ADMIN -D email_int=CTG_EMAIL_INT
-- Idempotent. Runs as the pipeline role; the bootstrap grants it SNOWFLAKE.BUDGET_CREATOR and
-- gives the SNOWFLAKE application USAGE on the email integration (budgets send email as it).

USE ROLE <% role %>;

-- Monthly budget over everything tagged COST_CENTER = 'clinical_trials': both warehouses plus
-- the database and everything it
-- contains, incl. serverless tasks, DMFs, and Cortex Search via tag inheritance.
GRANT CREATE SNOWFLAKE.CORE.BUDGET ON SCHEMA <% db %>.OPS TO ROLE <% role %>;
CREATE SNOWFLAKE.CORE.BUDGET IF NOT EXISTS <% db %>.OPS.CTG_MONTHLY_BUDGET();
CALL <% db %>.OPS.CTG_MONTHLY_BUDGET!SET_SPENDING_LIMIT(150);
CALL <% db %>.OPS.CTG_MONTHLY_BUDGET!SET_EMAIL_NOTIFICATIONS('<% email_int %>', 'alerts@example.com');
CALL <% db %>.OPS.CTG_MONTHLY_BUDGET!SET_NOTIFICATION_THRESHOLD(80);
CALL <% db %>.OPS.CTG_MONTHLY_BUDGET!ADD_RESOURCE_TAG(
    (SELECT SYSTEM$REFERENCE('TAG', '<% db %>.OPS.COST_CENTER', 'SESSION', 'applybudget')),
    'clinical_trials');
