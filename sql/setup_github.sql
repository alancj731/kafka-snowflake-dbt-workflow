-- One-time setup that lets GitHub Actions deploy the dbt project. No key or password: GitHub proves who it is with a
-- token that only lasts for the run, and Snowflake only accepts it from this repository's "production" environment,
-- which only the main branch can use (infra/setup-github-deploy.sh creates it).
-- Select everything (Ctrl+A) before running, or only the line under the cursor runs. Safe to run again.
USE ROLE ACCOUNTADMIN;

-- In a copy of this repository, replace the part before ":environment" with the sub_claim_prefix that this shows:
--   gh api repos/<owner>/<repository>/actions/oidc/customization/sub
CREATE USER IF NOT EXISTS GITHUB_USER
  TYPE = SERVICE
  WORKLOAD_IDENTITY = (
    TYPE = OIDC
    ISSUER = 'https://token.actions.githubusercontent.com'
    SUBJECT = 'repo:alancj731@114266507/kafka-snowflake-dbt-workflow@1509052470:environment:production'
  )
  DEFAULT_ROLE = DBT_ROLE
  DEFAULT_WAREHOUSE = ECOMMERCE_WH;

-- It can do what dbt and Airflow can, and no more. DBT_ROLE owns the deployed project, so it may replace it.
GRANT ROLE DBT_ROLE TO USER GITHUB_USER;

-- A deploy uploads the files to a temporary stage first.
GRANT CREATE STAGE ON SCHEMA ECOMMERCE_DW.CORE TO ROLE DBT_ROLE;

-- Should list ECOMMERCE_DBT with DBT_ROLE in the "owner" column.
SHOW DBT PROJECTS IN SCHEMA ECOMMERCE_DW.CORE;
