#!/usr/bin/env bash
# Starts (or updates) the Snowflake connector on the Kafka Connect VM, then shows its status. Reads .env.
#
#   infra/deploy-connector.sh            # create or update
#   infra/deploy-connector.sh --status   # only show the status
set -euo pipefail
cd "$(dirname "$0")/.."

set -a; source .env; set +a
: "${GCP_PROJECT:?is empty in .env}" "${GCP_REGION:?is empty in .env}" "${SNOWFLAKE_ACCOUNT:?is empty in .env}"
VM=kafka-connect-winnipeg-datafan
API=http://127.0.0.1:8083/connectors/snowflake-sink

on_vm() {
  gcloud compute ssh "$VM" --project "$GCP_PROJECT" --zone "$GCP_REGION-b" --tunnel-through-iap --quiet \
    --ssh-key-expire-after=30m --command "$1" 2> >(grep -viE 'numpy|increasing_the_tcp|^WARNING: *$|^$' >&2)
}

if [[ "${1:-}" != --status ]]; then
  sed "s|<SNOWFLAKE_ACCOUNT>|$SNOWFLAKE_ACCOUNT|" connect/snowflake-sink.json |
    on_vm "curl -sS -X PUT -H 'Content-Type: application/json' --data-binary @- -w '\nHTTP %{http_code}\n' $API/config"
  sleep 15
fi
on_vm "curl -sS $API/status"
echo
