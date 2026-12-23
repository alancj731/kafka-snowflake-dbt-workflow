"""
Hourly: are new events arriving? -> run dbt inside Snowflake -> are the reports up to date?

    check_new_events  >>  run_dbt  >>  check_reports
"""

from datetime import timedelta

import pendulum
from airflow.sdk import dag, task

DBT_PROJECT = "ECOMMERCE_DW.CORE.ECOMMERCE_DBT"

# The generator runs every 15 minutes, and quiet periods without orders last up to about 20. More than 35 minutes
# means that events stopped: the generator, Kafka or Kafka Connect missed several runs.
MAX_AGE_MINUTES = 35


def query(sql: str) -> list[tuple]:
    from airflow.providers.snowflake.hooks.snowflake import SnowflakeHook

    return SnowflakeHook(snowflake_conn_id="snowflake_default").get_records(sql)


@dag(
    dag_id="ecommerce_pipeline",
    description="Check that events are arriving, run dbt in Snowflake, check the reports",
    schedule="5 * * * *",  # after the events that the generator sends on the hour have arrived
    start_date=pendulum.datetime(2026, 12, 1, tz="UTC"),
    catchup=False,
    max_active_runs=1,
    default_args={"retries": 1, "retry_delay": timedelta(minutes=2), "execution_timeout": timedelta(minutes=15)},
    tags=["ecommerce", "dbt"],
)
def ecommerce_pipeline():

    @task
    def check_new_events():
        """Fails when a topic has loaded nothing lately, so that dbt doesn't quietly rebuild old data."""
        topics = ["ORDERS", "PAYMENTS", "INVENTORY", "SHIPMENTS"]
        ages = query(
            " UNION ALL ".join(
                f"""SELECT '{topic}', DATEDIFF(minute,
                        MAX(TO_TIMESTAMP_NTZ(RECORD_METADATA:SnowflakeConnectorPushTime::NUMBER, 3)), SYSDATE())
                    FROM ECOMMERCE_DW.RAW.{topic}"""
                for topic in topics
            )
        )
        for topic, age in ages:
            print(f"{topic}: last event loaded {age} minutes ago")
        stale = [topic for topic, age in ages if age is None or age > MAX_AGE_MINUTES]
        if stale:
            raise ValueError(
                f"No new events for over {MAX_AGE_MINUTES} minutes in {', '.join(stale)}. "
                "Check the Cloud Run job, then the Kafka VM, then the Kafka Connect VM."
            )

    @task
    def run_dbt():
        """Builds and tests every model. Snowflake raises an error if a model or test fails."""
        for row in query(f"EXECUTE DBT PROJECT {DBT_PROJECT} ARGS = 'build'"):
            print(row[-1])  # dbt's own output

    @task
    def check_reports():
        """The newest order must be recent, and the daily sales report must include its day."""
        [(age, order_date, report_date)] = query(
            """
            SELECT DATEDIFF(minute, CONVERT_TIMEZONE('UTC', MAX(ORDERED_AT))::TIMESTAMP_NTZ, SYSDATE()),
                   MAX(ORDER_DATE),
                   (SELECT MAX(SALES_DATE) FROM ECOMMERCE_DW.MARTS.MART_DAILY_SALES)
            FROM ECOMMERCE_DW.CORE.FCT_ORDERS
            """
        )
        print(f"Newest order: {age} minutes old, on {order_date}. Daily sales go up to {report_date}.")
        if age is None or age > MAX_AGE_MINUTES or report_date != order_date:
            raise ValueError("dbt ran, but the reports are not up to date.")

    check_new_events() >> run_dbt() >> check_reports()


ecommerce_pipeline()
