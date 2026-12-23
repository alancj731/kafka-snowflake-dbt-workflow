# Step-by-Step Guide

- [Phase 1: Event generator on Cloud Run](#phase-1-event-generator-on-cloud-run)
- [Phase 2: Kafka to Snowflake](#phase-2-kafka-to-snowflake)
- [Phase 3: dbt inside Snowflake](#phase-3-dbt-inside-snowflake)
- [Phase 4: Airflow](#phase-4-airflow)
- [Phase 5: Grafana](#phase-5-grafana)
- [Phase 6: CI/CD](#phase-6-cicd)
- [Costs](#costs)

> Snowflake's trial lasts 30 days from sign-up. Phase 1 doesn't need it, so sign up when you reach Phase 2.

---

## Phase 1: Event generator on Cloud Run

### 1.1 Try it locally (no accounts needed)

You need podman or docker. The .NET SDK isn't required, because the image builds the app.

```bash
podman build -t event-generator generator/

# Print the last complete 10-minute window
podman run --rm -e SIMULATION_START=2026-12-01T00:00:00Z event-generator --dry-run
```

Send it to a local Kafka broker:

```bash
podman run -d --name ecommerce-kafka -p 127.0.0.1:9092:9092 docker.io/apache/kafka:4.4.0

gen() { podman run --rm --network host -e SIMULATION_START=2026-12-01T00:00:00Z event-generator "$@"; }
gen --create-topics
gen

podman exec ecommerce-kafka /opt/kafka/bin/kafka-console-consumer.sh \
  --bootstrap-server localhost:9092 --topic orders --from-beginning --timeout-ms 5000

podman rm -f ecommerce-kafka     # when finished
```

Run the unit tests without installing .NET:

```bash
podman run --rm --security-opt label=disable -v "$PWD/generator":/src -w /src \
  mcr.microsoft.com/dotnet/sdk:10.0 dotnet test --solution EventGenerator.slnx
```

### 1.2 Configure

```bash
cp .env.example .env      # then fill in GCP_PROJECT
```

`SIMULATION_START` is the day the store opened. Pick it once: changing it, or `ORDERS_PER_MINUTE`, changes every
simulated order, and the new events would no longer match those already in Kafka.

### 1.3 Create the Kafka VM

```bash
infra/create-kafka-vm.sh
```

It creates a private network and an `e2-micro` VM named `kafka-winnipeg-datafan` (1 GB of memory, 30 GB disk) that
runs Kafka in Docker. Kafka has no login, so the firewall is what protects it: port 9092 is open only inside the
private network, and SSH only through Google's authenticated tunnel:

```bash
VM="kafka-winnipeg-datafan --project <project> --zone us-east1-b"

gcloud compute ssh $VM --tunnel-through-iap                    # then e.g.: sudo docker logs kafka
gcloud compute instances get-serial-port-output $VM            # start-up log
gcloud compute instances stop $VM                              # stop paying for it; messages stay on disk
gcloud compute instances start $VM
```

The VM needs its public IP address only to download software. Remove it after the first start to save about $3.65 a
month, and add it back before upgrading Kafka. Neither command restarts the VM:

```bash
gcloud compute instances delete-access-config $VM --access-config-name external-nat    # remove
gcloud compute instances add-access-config $VM --access-config-name external-nat       # add again
```

If you stop the VM, pause the schedule too (1.6), otherwise every run fails until it is back.

To give it more memory, stop it, run `gcloud compute instances set-machine-type $VM --machine-type e2-small`, and
start it again. Only `e2-micro` is free.

### 1.4 Deploy the generator

```bash
infra/deploy-generator.sh
```

It builds and pushes the image, deploys the `event-generator` job inside the private network, creates the topics, and
schedules the job at :00, :15, :30 and :45 of every hour. Two service accounts keep permissions small: the one the job runs as has no
roles of its own, and the scheduler's can only start this job.

### 1.5 Backfill the history (once)

The script prints this command at the end. Run it **after** the schedule exists:

```bash
gcloud run jobs execute event-generator --project <project> --region us-east1 \
  --args=--from,2026-12-01T00:00:00Z --wait
```

If a scheduled run overlaps the backfill, some events arrive twice. That is harmless, because staging removes
duplicates by `event_id`. The other order could leave a gap. The backfill also contains the opening stock, so
stock levels are wrong without it.

✅ **Checkpoint:** all four topics have messages (`kafka-get-offsets.sh` on the VM), and new ones arrive every 15 minutes.

### 1.6 Operate

```bash
L="--project <project> --location us-east1"; R="--project <project> --region us-east1"

gcloud run jobs executions list --job event-generator $R       # recent runs
gcloud scheduler jobs run event-generator $L                   # run now
gcloud scheduler jobs pause event-generator $L                 # stop
gcloud scheduler jobs resume event-generator $L                # start again, then fill the gap:
gcloud run jobs execute event-generator $R --args=--from,<time it was paused>
```

- A run that fails is retried once. If it still fails, its window is missing: backfill it with `--from` and `--to`.
- Each run logs one JSON line (`window published` or `window not fully published`) with event counts and, on
  failure, the reason.
- To change the interval, edit `SCHEDULE` and `WINDOW_MINUTES` in the deploy script together, then run it again.
  Afterwards run a backfill `--from` an hour earlier, because the switch can leave a gap of a few minutes.

- The free trial ends after 90 days or $300, and Google then stops everything. Upgrade the billing account before
  that to keep it running.

### 1.7 Use a hosted Kafka cluster instead

The generator and the deploy script also support hosted clusters. Nothing has to be copied, because the generator can
recreate its whole history:

1. Set `KAFKA_BOOTSTRAP_SERVERS` in `.env`, plus the login: for **Confluent Cloud**, `KAFKA_API_KEY` and
   `KAFKA_API_SECRET`; for **Aiven**, save its CA certificate, access certificate and access key as `secrets/ca.pem`,
   `secrets/service.cert` and `secrets/service.key`. (Aiven's free tier closes on January 16, 2027.)
2. Run `infra/deploy-generator.sh`. It stores the login in Secret Manager, creates the topics and switches the job over.
3. Run the backfill from 1.5 again. The `event_id`s are the same as before, so anything already in Snowflake is
   recognised as a duplicate.

---

## Phase 2: Kafka to Snowflake

Kafka Connect runs on its own VM with the
[Snowflake connector v4](https://docs.snowflake.com/en/user-guide/kafka-connector/index), which streams every event into
the `RAW` schema within seconds.

1. Sign up for Snowflake and put your account identifier in `.env` as `SNOWFLAKE_ACCOUNT` (the first part of your
   account URL).
2. Create the key that Kafka Connect logs in with, and the setup script:
   ```bash
   infra/create-snowflake-key.sh
   ```
3. Run all of `secrets/snowflake-setup.sql` in a Snowflake SQL file. It creates the database, schemas, warehouse, spending
   limit and a login for Kafka Connect.
4. Create the VM (`kafka-connect-winnipeg-datafan`, `e2-small`), then start the connector:
   ```bash
   infra/create-connect-vm.sh
   infra/deploy-connector.sh
   infra/deploy-connector.sh --status     # later: connector and task should both be RUNNING
   ```

✅ **Checkpoint:** `RAW` has the tables `ORDERS`, `PAYMENTS`, `INVENTORY` and `SHIPMENTS`. Each row holds one event as JSON
in `RECORD_CONTENT`, and where it came from (topic, partition, offset) in `RECORD_METADATA`:

```sql
SELECT RECORD_CONTENT:event_type::STRING AS EVENT_TYPE, COUNT(*) AS EVENTS
FROM ECOMMERCE_DW.RAW.ORDERS GROUP BY 1;
```

How far it has got, on the Kafka VM (`LAG` is what still has to be loaded):

```bash
sudo docker exec -e KAFKA_HEAP_OPTS=-Xmx128m kafka /opt/kafka/bin/kafka-consumer-groups.sh \
  --bootstrap-server 10.10.0.10:9092 --describe --group connect-snowflake-sink
```

The Connect VM keeps a public IP address, because it has to reach Snowflake, but the firewall lets nothing in except SSH
through Google's tunnel. Connect stores its settings and progress in Kafka (the `connect-*` topics), so the VM can be
stopped or rebuilt without losing its place, as long as it catches up within Kafka's 7 days.

*Demo:* stop the Connect VM, let events pile up, start it again, and show that nothing is lost.

---

## Phase 3: dbt inside Snowflake

dbt turns the raw JSON into clean tables. The project is in `dbt/`, and
[Snowflake runs it](https://docs.snowflake.com/en/user-guide/data-engineering/dbt-projects-on-snowflake), so your computer
doesn't need to be on. It uses no extra dbt packages, because downloading them needs network access that Snowflake's
quickstart says trial accounts don't have.

1. In Snowflake, run all of `sql/setup_dbt.sql`. It creates `DBT_ROLE`, which can read `RAW` and build in the other schemas.
2. Open **Projects → Workspaces → + Add New → Upload Folder** and choose the `dbt` folder. Check that `models` arrived
   too; if not, upload `dbt/models` into the `dbt` folder separately.
3. Refresh the page and open `dbt_project.yml`. At the bottom, the dot next to **Profile dev** should be green.
4. Click the arrow next to **Compile**, choose **Build** and run it.

✅ **Checkpoint:** the output ends with `PASS=73` and `ERROR=0`, and this returns one row per day:

```sql
SELECT * FROM ECOMMERCE_DW.MARTS.MART_DAILY_SALES ORDER BY SALES_DATE DESC;
```

| Layer | What it does |
|---|---|
| `STAGING` | One table per topic: typed columns, one row per `event_id`. Each run reads only newly loaded events. |
| `CORE` | `dim_customers`, `dim_products` and four fact tables, rebuilt on every run |
| `MARTS` | Daily sales, product performance, customers, shipping |

### Run it every hour

1. In the workspace, open `dbt_project.yml` and click **Connect → Deploy dbt project**. Use role `DBT_ROLE`, warehouse
   `ECOMMERCE_WH`, location `ECOMMERCE_DW.CORE` and name `ECOMMERCE_DBT`.
2. Run all of `sql/schedule_dbt.sql`. It creates a task that runs `dbt build` at 5 past every hour, and starts the first
   run right away.

```sql
-- Recent runs
SELECT STATE, SCHEDULED_TIME, COMPLETED_TIME, ERROR_MESSAGE
FROM TABLE(ECOMMERCE_DW.INFORMATION_SCHEMA.TASK_HISTORY(TASK_NAME => 'RUN_DBT_HOURLY'))
ORDER BY SCHEDULED_TIME DESC;

-- Pause it (RESUME starts it again)
ALTER TASK ECOMMERCE_DW.CORE.RUN_DBT_HOURLY SUSPEND;
```

After changing the project, edit the files here, upload them again, and deploy to the same `ECOMMERCE_DBT` project (from
Phase 6 on, GitHub Actions does this for you). The
schedule runs the deployed copy, not the workspace files.

---

## Phase 4: Airflow

Airflow runs on its own VM (`airflow-winnipeg-datafan`, `e2-medium`) and takes over the hourly dbt run. Its workflow,
`airflow/dags/ecommerce_pipeline.py`, has three steps:

| Step | What it does |
|---|---|
| `check_new_events` | Fails if a topic has loaded nothing for 35 minutes, so a stopped generator or Kafka VM gets noticed |
| `run_dbt` | Runs the deployed dbt project in Snowflake: all models and tests |
| `check_reports` | Fails if the newest order or the daily sales report is out of date |

1. Create Airflow's key and its setup script, then run all of `secrets/snowflake-setup-airflow.sql` in Snowflake:
   ```bash
   infra/create-snowflake-key.sh
   ```
2. Create the VM:
   ```bash
   infra/create-airflow-vm.sh
   ```
3. Open Airflow at http://localhost:8080. The user is `admin` and the password is in `secrets/airflow_admin_password`:
   ```bash
   infra/open-airflow.sh
   ```
4. Switch on `ecommerce_pipeline`. That starts the latest hourly run by itself.
5. When it succeeds, switch off the Snowflake schedule, so that dbt doesn't run twice:
   ```sql
   USE ROLE DBT_ROLE;
   ALTER TASK ECOMMERCE_DW.CORE.RUN_DBT_HOURLY SUSPEND;
   ```

✅ **Checkpoint:** all three steps are green in Airflow.

After changing something in `airflow/`, run `infra/create-airflow-vm.sh` again. It sends the new files and restarts the VM.
Nothing on the VM is reachable from the internet; the web page only opens through Google's authenticated SSH tunnel.

*Demo:* pause the generator's schedule in Cloud Scheduler for an hour, and show `check_new_events` turning red.

---

## Phase 5: Grafana

Dashboards and alerts in Grafana Cloud's free plan, which includes the Snowflake plugin. They are stored in `grafana/`:

| Dashboard | What it shows | Data from |
|---|---|---|
| Sales | Revenue, orders, payments, top products, provinces, late deliveries, low stock | Snowflake |
| Pipeline health | How long ago events arrived and dbt ran, events per hour, duplicates | Snowflake |
| Kafka | New messages, and messages that Kafka Connect hasn't loaded yet (consumer lag) | Grafana Alloy on the Kafka Connect VM |

| Alert | Goes off when |
|---|---|
| Events have stopped arriving | A topic has had no new messages for about 35 minutes |
| Kafka Connect isn't loading into Snowflake | Messages have been waiting for over 10 minutes |
| Kafka can't be reached | Kafka or the monitoring hasn't answered for about 10 minutes |

The alerts use Kafka's numbers, because checking Snowflake every minute would use up credits.

**Set up Grafana**

1. Create a free account at https://grafana.com. Put your address in `.env` as `GRAFANA_URL`, and the email address you
   signed up with as `ALERT_EMAIL`: the free plan only sends email to members of the account.
2. Create Grafana's key and its setup script, then run all of `secrets/snowflake-setup-grafana.sql` in Snowflake. Grafana
   can only read the reports and the raw events:
   ```bash
   infra/create-snowflake-key.sh
   ```
3. In Grafana, install the **Snowflake** plugin: `<GRAFANA_URL>/plugins/grafana-snowflake-datasource`.
4. Under `<GRAFANA_URL>/org/serviceaccounts`, add a service account with the **Admin** role, create a token, and save it
   as `secrets/grafana_token`.

**Set up the Kafka monitoring**

5. Under `<GRAFANA_URL>/a/grafana-auth-app`, create an access policy with only **metrics: Write**, add a token to it, and
   save it as `secrets/grafana_metrics_token`. Fill in `GRAFANA_METRICS_URL` and `GRAFANA_METRICS_USER` in `.env`.
6. Install the monitoring. It doesn't restart Kafka Connect:
   ```bash
   infra/deploy-monitoring.sh
   ```

**Upload the dashboards and alerts**

7. ```bash
   infra/deploy-grafana.sh
   ```

✅ **Checkpoint:** all three dashboards show data, and the alerts are listed as Normal under Alerting.

Running `deploy-grafana.sh` again replaces the dashboards and alerts. To keep a change made in Grafana, export it as
JSON and save it over the file first. An open Sales or Pipeline health page wakes the Snowflake warehouse at every
refresh, so they refresh slowly (every hour and every 15 minutes).

*Demo:* on the Kafka Connect VM, run `sudo docker stop kafka-connect`. The waiting messages rise after the next run of the
generator, and the alert follows about 10 minutes later. `sudo docker start kafka-connect` brings them back to 0.

---

## Phase 6: CI/CD

`.github/workflows/ci-cd.yml` tests every push and pull request. On `main`, it then deploys what changed since the last
successful run:

| Changed | What GitHub Actions runs |
|---|---|
| `dbt/` | `snow dbt deploy`: replaces the deployed project. Airflow's next hourly run uses it |
| `generator/` (not its tests) | `infra/deploy-generator.sh --image-only`: replaces the program, not the job's settings or schedule |
| `airflow/` | `infra/create-airflow-vm.sh --files-only`: sends the files without restarting the VM |
| `grafana/` | `infra/deploy-grafana.sh` |

dbt goes before the generator, so the models already know about new event fields when they arrive. The dbt test doesn't
connect to Snowflake, so mistakes in the SQL itself only show up in Airflow's next run.

From now on, change dbt in this repository and not in the Snowflake workspace: the next deploy replaces what is there.

**Set it up (once)**

1. Phases 1 to 5 have to be deployed already. Install the [GitHub CLI](https://cli.github.com) and run `gh auth login`.
2. Under `<GRAFANA_URL>/org/serviceaccounts`, open your service account, add a second token called `github`, and save it as
   `secrets/grafana_github_token`. With its own token, you can cut GitHub off without affecting your computer.
3. Give GitHub access. The script creates a Google Cloud account that only this repository's `main` branch can use, and
   saves the Grafana token in a GitHub environment called `production`:
   ```bash
   infra/setup-github-deploy.sh
   ```
4. In Snowflake, run all of `sql/setup_github.sql`. It creates a login for GitHub that has no key. The result should show
   `ECOMMERCE_DBT` with the owner `DBT_ROLE`.
5. Wait about 5 minutes for the permissions to work, then push to `main`. The first run deploys all four parts.

✅ **Checkpoint:** every job is green under **Actions** on GitHub.

**Operate**

- **Deploy everything again:** Actions → CI/CD → **Run workflow**.
- **Undo a bad change:** `git revert <commit>`, then push. That deploys the previous version again.
- **A deploy failed:** open the job to see why. For Airflow, the reason is on its VM, in `/var/log/airflow-deploy.log`, because
  the logs on GitHub are public.
- **Changes made by hand in Grafana** to these dashboards and alerts are lost at the next deploy, as in Phase 5.
- **Cut off GitHub's access:** delete the `github` token in Grafana, run `ALTER USER GITHUB_USER SET DISABLED = TRUE;` in
  Snowflake, and run `gcloud iam service-accounts disable github-deployer@<project>.iam.gserviceaccount.com`.

---

## Costs

Checked December 2026.

| Service | Usage | Cost |
|---|---|---|
| Cloud Run job | 96 runs a day, each billed for at least 1 minute of 1 vCPU: about 175,000 vCPU-seconds a month | Free: under the 240,000 a month that each billing account gets |
| Cloud Scheduler | 1 job | Free for the first 3 jobs per billing account, then $0.10 a month |
| Kafka VM | One `e2-micro` | Free in `us-east1`, `us-central1` and `us-west1` (one per billing account) |
| Kafka VM's disk | 30 GB standard | $0.04 per GB: $1.20 a month. The first 30 GB per billing account are free, but other VMs' disks count too, even while stopped |
| Kafka VM's public IP address | Removed after setup | $0 (otherwise $0.005 an hour, about $3.65 a month) |
| Kafka Connect VM | `e2-small`, 20 GB disk, public IP address | About $17 a month if it always runs: $12.23 + $0.80 + $3.65. Stopped, only the disk is charged |
| Airflow VM | `e2-medium`, 30 GB balanced disk, public IP address | About $31 a month if it always runs: $24.46 + $3 + $3.65. Stopped, only the disk is charged |
| GitHub Actions | A few minutes per push | Free for public repositories |
| Snowflake | 24 dbt runs a day of about 20 seconds, plus a minute before the warehouse pauses | About 16 credits a month from the trial; the limit is set to 40 |

Every deploy pushes a new image to Artifact Registry, so delete old ones now and then. Pause the schedule when you
don't need fresh data.
