-- One-time setup for Airflow. infra/create-snowflake-key.sh fills in the public key and writes the ready-to-run
-- copy to secrets/snowflake-setup-airflow.sql.
-- Select everything (Ctrl+A) before running, or only the line under the cursor runs. Safe to run again.
USE ROLE ACCOUNTADMIN;

-- A service user: it has no password and can only log in with the key. It can do what dbt can, and no more.
CREATE USER IF NOT EXISTS AIRFLOW_USER TYPE = SERVICE DEFAULT_ROLE = DBT_ROLE DEFAULT_WAREHOUSE = ECOMMERCE_WH;
ALTER USER AIRFLOW_USER SET RSA_PUBLIC_KEY = '<PUBLIC_KEY>';
GRANT ROLE DBT_ROLE TO USER AIRFLOW_USER;

-- Should list DBT_ROLE.
SHOW GRANTS TO USER AIRFLOW_USER;
