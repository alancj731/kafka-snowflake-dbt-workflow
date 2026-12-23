#!/usr/bin/env bash
# Runs as root on the Airflow VM at every boot. Installs Docker the first time, then (re)starts Airflow.
# Progress: gcloud compute instances get-serial-port-output airflow-winnipeg-datafan
set -euo pipefail

metadata() { curl -sf -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/$1"; }
secret() {   # reads a secret, given as projects/.../secrets/...
  local token
  token=$(metadata service-accounts/default/token | sed -E 's/.*"access_token":"([^"]+)".*/\1/')
  curl -sf -H "Authorization: Bearer $token" "https://secretmanager.googleapis.com/v1/$1/versions/latest:access" |
    tr -d ' \n' | sed -E 's/.*"data":"([^"]+)".*/\1/' | base64 -d
}

if [[ ! -f /swapfile ]]; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile
fi
swapon --show | grep -q /swapfile || swapon /swapfile

if ! command -v docker-compose >/dev/null; then
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends docker.io docker-cli docker-compose
fi

# The airflow/ folder of the project, sent along by create-airflow-vm.sh.
APP=/opt/ecommerce-airflow
mkdir -p "$APP/dags"
find "$APP/dags" -mindepth 1 -delete   # empties the folder but keeps it, because running containers have it mounted
metadata attributes/airflow-files | base64 -d | tar xz --no-same-owner -C "$APP"
chmod -R a+rX "$APP/dags"

# The key for Snowflake, readable only by the user inside the containers (50000).
install -d -m 700 -o 50000 -g 0 "$APP/keys"
secret "$(metadata attributes/snowflake-key-secret)" > "$APP/keys/new"
chown 50000:0 "$APP/keys/new"
chmod 400 "$APP/keys/new"
mv -f "$APP/keys/new" "$APP/keys/snowflake_key.p8"

# Passwords and keys that only this VM uses are created once and then kept.
umask 077
if [[ ! -f "$APP/generated.env" ]]; then
  cat > "$APP/generated.env" <<END
POSTGRES_PASSWORD=$(openssl rand -hex 24)
FERNET_KEY=$(openssl rand -base64 32 | tr '+/' '-_')
API_SECRET_KEY=$(openssl rand -hex 32)
JWT_SECRET=$(openssl rand -hex 32)
END
fi
{
  cat "$APP/generated.env"
  echo "SNOWFLAKE_ACCOUNT=$(metadata attributes/snowflake-account)"
  echo "ADMIN_PASSWORD=$(secret "$(metadata attributes/admin-password-secret)")"
} > "$APP/.env"

cd "$APP"
docker-compose pull -q
docker-compose up -d --remove-orphans

for _ in {1..90}; do
  health=$(curl -sf http://127.0.0.1:8080/api/v2/monitor/health || true)
  if python3 -c '
import json, sys
parts = json.loads(sys.argv[1])
sys.exit(any(parts[p]["status"] != "healthy" for p in ("metadatabase", "scheduler", "dag_processor")))' "$health" 2>/dev/null
  then
    echo "AIRFLOW READY"
    free -m
    exit 0
  fi
  sleep 5
done
echo "AIRFLOW NOT READY"
docker-compose ps -a
docker-compose logs --tail 25
exit 1
