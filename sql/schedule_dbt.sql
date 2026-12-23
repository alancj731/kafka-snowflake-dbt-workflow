-- Runs dbt every hour inside Snowflake. Run it once the dbt project is deployed as ECOMMERCE_DW.CORE.ECOMMERCE_DBT.
-- Select everything (Ctrl+A) before running, or only the line under the cursor runs. Safe to run again.
-- Don't run it while Airflow runs dbt: it switches this schedule back on, and dbt would run twice an hour.
USE ROLE ACCOUNTADMIN;
GRANT CREATE TASK ON SCHEMA ECOMMERCE_DW.CORE TO ROLE DBT_ROLE;
GRANT EXECUTE TASK ON ACCOUNT TO ROLE DBT_ROLE;

-- Hourly runs could use up the first limit of 20 credits a month.
ALTER RESOURCE MONITOR ECOMMERCE_MONITOR SET CREDIT_QUOTA = 40;

USE ROLE DBT_ROLE;
USE WAREHOUSE ECOMMERCE_WH;
ALTER TASK IF EXISTS ECOMMERCE_DW.CORE.RUN_DBT_HOURLY SUSPEND;

-- At 5 past the hour, when the events the generator sends on the hour have arrived.
CREATE OR ALTER TASK ECOMMERCE_DW.CORE.RUN_DBT_HOURLY
  WAREHOUSE = ECOMMERCE_WH
  SCHEDULE = 'USING CRON 5 * * * * UTC'
  USER_TASK_TIMEOUT_MS = 900000
  SUSPEND_TASK_AFTER_NUM_FAILURES = 3
AS
  EXECUTE DBT PROJECT ECOMMERCE_DW.CORE.ECOMMERCE_DBT ARGS = 'build';

ALTER TASK ECOMMERCE_DW.CORE.RUN_DBT_HOURLY RESUME;   -- new tasks start switched off
EXECUTE TASK ECOMMERCE_DW.CORE.RUN_DBT_HOURLY;        -- the first run, now

-- Should list RUN_DBT_HOURLY with the state "started".
SHOW TASKS LIKE 'RUN_DBT_HOURLY' IN SCHEMA ECOMMERCE_DW.CORE;
