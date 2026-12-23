#!/usr/bin/env bash
# Makes Airflow's web page available at http://localhost:8080 while this script runs. Stop it with Ctrl+C.
#
#   infra/open-airflow.sh
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

echo "Airflow: http://localhost:8080   user: admin   password: in secrets/airflow_admin_password"
echo "Leave this running while you use it. Ctrl+C stops it."
exec gcloud compute ssh airflow-winnipeg-datafan --project "$GCP_PROJECT" --zone "$GCP_REGION-b" \
  --tunnel-through-iap -- -N -L 8080:localhost:8080 -o ExitOnForwardFailure=yes
