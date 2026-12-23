#!/usr/bin/env bash
# Creates the keys that Kafka Connect, Airflow and Grafana log in to Snowflake with, and the setup scripts to run there.
# Existing keys are kept. The private keys stay in secrets/ (not in Git) and in Secret Manager.
#
#   infra/create-snowflake-key.sh
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p secrets

create() {   # key file, setup script, ready-to-run copy
  [[ -s $1 ]] || openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$1" 2>/dev/null
  local public_key
  public_key=$(openssl pkey -in "$1" -pubout | grep -v -- '-----' | tr -d '\n')
  sed "s|<PUBLIC_KEY>|$public_key|" "$2" > "$3"
  echo "$3"
}

echo "Run these in Snowflake (they contain only public keys):"
create secrets/snowflake_key.p8 sql/setup.sql secrets/snowflake-setup.sql
create secrets/snowflake_airflow_key.p8 sql/setup_airflow.sql secrets/snowflake-setup-airflow.sql
create secrets/snowflake_grafana_key.p8 sql/setup_grafana.sql secrets/snowflake-setup-grafana.sql
