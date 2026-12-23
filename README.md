# Real-Time E-commerce Data Platform

[![CI/CD](https://github.com/alancj731/kafka-snowflake-dbt-workflow/actions/workflows/ci-cd.yml/badge.svg?branch=main)](https://github.com/alancj731/kafka-snowflake-dbt-workflow/actions/workflows/ci-cd.yml)

A data platform for a simulated online store. A **.NET** generator on **Google Cloud Run** sends orders,
payments, stock changes and shipments to **Kafka** every 15 minutes. They land in **Snowflake**, are modelled
with **dbt**, orchestrated by **Airflow** and monitored in **Grafana**.

👉 Setup and the phase-by-phase plan are in **[GUIDE.md](GUIDE.md)**.

| Phase | What | Status |
|---|---|---|
| 1 | Kafka VM; .NET event generator as a Cloud Run job on a schedule | Running |
| 2 | Kafka Connect on its own VM → Snowflake `RAW` | Running |
| 3 | dbt inside Snowflake: staging, core, marts, tests | Running, every hour |
| 4 | Airflow on its own VM: checks for new events, runs dbt, checks the reports | Running |
| 5 | Grafana: dashboards for sales, pipeline health and Kafka; alerts by email | Running |
| 6 | GitHub Actions: tests every change, then deploys dbt, the generator, the Airflow workflow and the dashboards | Running |

## Architecture

![Events go from a generator on Cloud Run through Kafka and Kafka Connect into Snowflake, where dbt turns them into reports. Airflow runs dbt every hour and Grafana monitors the pipeline.](docs/architecture.svg)

The numbers are the phases in the table above and in the guide.

1. **Generate and queue.** Every 15 minutes, Cloud Scheduler starts a .NET job on Cloud Run. It simulates the store and
   sends the events of those 15 minutes to Kafka. Kafka keeps them for 7 days, so later steps can stop and catch up. Only
   machines inside the private network can reach it.
2. **Load.** Kafka Connect streams each event into Snowflake's `RAW` schema within seconds, unchanged.
3. **Transform.** dbt runs inside Snowflake. It cleans the events and removes duplicates (`STAGING`), builds fact and
   dimension tables (`CORE`), then the reports (`MARTS`), and tests the results.
4. **Orchestrate.** Every hour, Airflow checks that new events have arrived, runs dbt, and checks that the reports are up
   to date.
5. **Monitor.** Grafana reads sales and data freshness from Snowflake. Kafka's own metrics come from Grafana Alloy, a small
   program on the Kafka Connect VM. Alerts go out by email.

## Screenshots

**Sales** (Grafana, from the Snowflake `MARTS` tables): revenue, orders, payments, top products, provinces, late
deliveries and low stock.

![Sales dashboard in Grafana](docs/screenshots/sales.png)

**Pipeline health** (Grafana): how fresh the data is, events per hour, and duplicates found in the raw events.

![Pipeline health dashboard in Grafana](docs/screenshots/pipeline-health.png)

**Kafka** (Grafana): a batch of new messages every 15 minutes, and how quickly Kafka Connect loads them into Snowflake.

![Kafka dashboard in Grafana](docs/screenshots/kafka.png)

**Airflow**: every hour, check for new events, run dbt, then check the reports.

![The ecommerce_pipeline workflow in Airflow](docs/screenshots/airflow.png)

## CI/CD

GitHub Actions tests every push and pull request. On `main`, it then deploys the parts that changed since the last
successful run, and only if every test passed.

![A run in GitHub Actions: four tests, then a check of what changed, then the deploys](docs/screenshots/ci-cd.png)

| Part | Tested by | Deployed by |
|---|---|---|
| Generator | Unit tests, then building the image and a dry run | GitHub Actions, to Cloud Run. If the new version can't start or reach Kafka, the previous one goes back |
| Airflow workflow | Loading it in the Airflow version that runs it | GitHub Actions, without restarting the VM |
| Grafana dashboards and alerts | Checking the JSON | GitHub Actions |
| dbt project | `dbt parse` finds broken references and settings, without connecting to Snowflake | GitHub Actions, to Snowflake. Airflow's next hourly run uses it |
| Scripts | ShellCheck | |

GitHub holds no Google Cloud or Snowflake key: each run proves who it is with a short-lived token, which they only accept
from this repository's `main` branch. The workflow is in [`.github/workflows/ci-cd.yml`](.github/workflows/ci-cd.yml).

## The generator

Each run starts from nothing, yet an order placed on Monday has to ship on Tuesday and arrive on Friday. The
usual answer is a database that remembers open orders. This generator needs none: **the store is a pure function
of time**. An order's whole life is derived from its id, so a run recreates the last 10 days of orders in memory
and sends only the events that fall inside its own 15-minute window.

That gives the pipeline useful guarantees:

- **No gaps or duplicates between runs.** A day of short windows adds up to exactly the same events as one full day (unit-tested).
- **Safe retries.** Re-sending a window sends the same `event_id`s, so consumers can remove duplicates.
- **Backfill.** Any past period can be generated with `--from` and `--to`.
- **Consistent data.** Every payment and shipment has an order, amounts match, and stock never goes negative.

### Events

Every event has `event_id`, `event_type` and `event_time` (UTC).

| Topic | Key | Event types | Other fields |
|---|---|---|---|
| `orders` | `order_id` | `order_created`, `order_cancelled` | `order_id`, `customer_id`, `product_id`, `quantity`, `unit_price`, `currency`, `channel`, `province`, `cancel_reason`* |
| `payments` | `order_id` | `payment_succeeded`, `payment_failed` | `payment_id`, `order_id`, `customer_id`, `attempt`, `method`, `amount`, `currency`, `failure_reason`* |
| `inventory` | `product_id` | `stock_initialized`, `stock_reserved`, `stock_released`, `stock_restocked` | `product_id`, `quantity_change`, `order_id`* |
| `shipments` | `order_id` | `shipment_created`, `shipment_delayed`, `shipment_delivered` | `shipment_id`, `order_id`, `carrier`, `province`, `estimated_delivery` |

\* only when it applies. Stock on hand is the running sum of `quantity_change` per product.

At the default 2 orders per minute this is about 15,000 events (3.5 MB of JSON) a day. Demand follows the time of
day and is higher at weekends, about 3% of orders are cancelled after two failed payments, and some carriers are
late more often than others.

## Repository

```
.github/workflows/ci-cd.yml    tests every change and deploys from main
generator/
  src/EventGenerator/          the console app
    Simulation/                the store: orders, payments, stock, shipping
    KafkaPublisher.cs          idempotent producer, topic creation
    GeneratorOptions.cs        arguments and environment variables
    Data/products.csv          product catalogue
  tests/EventGenerator.Tests/
  Dockerfile
connect/                       Kafka Connect image with the Snowflake connector
sql/setup.sql                  Snowflake database, warehouse, spending limit and login
sql/setup_dbt.sql              role that dbt runs with
sql/schedule_dbt.sql           runs dbt every hour without Airflow
sql/setup_airflow.sql          login that Airflow uses
sql/setup_grafana.sql          read-only login that Grafana uses
sql/setup_github.sql           login that GitHub Actions deploys dbt with, without a key
airflow/                       Airflow workflow and Docker Compose file
grafana/                       Grafana dashboards and alerts
monitoring/config.alloy        reads Kafka's numbers and sends them to Grafana
dbt/                           dbt project: models, tests and the product list
docs/                          the pictures in this README
infra/
  create-kafka-vm.sh           private network + Kafka VM
  kafka-vm-startup.sh          runs on that VM: installs and starts Kafka
  create-connect-vm.sh         Kafka Connect VM
  connect-vm-startup.sh        runs on that VM: installs and starts Kafka Connect
  create-snowflake-key.sh      keys that Kafka Connect, Airflow and Grafana log in with
  deploy-connector.sh          starts the Snowflake connector
  create-airflow-vm.sh         creates the Airflow VM
  airflow-vm-startup.sh        runs on that VM: installs and starts Airflow
  open-airflow.sh              opens Airflow in your browser
  deploy-grafana.sh            connects Grafana to Snowflake, uploads the dashboards and alerts
  deploy-monitoring.sh         installs the Kafka monitoring on the Kafka Connect VM
  deploy-generator.sh          Cloud Run job + Cloud Scheduler
  setup-github-deploy.sh       lets GitHub Actions deploy, without a Google Cloud key
```
