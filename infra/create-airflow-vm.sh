#!/usr/bin/env bash
# Creates a VM that runs Airflow, next to the Kafka VMs. Reads .env. Run create-kafka-vm.sh and
# create-snowflake-key.sh first. Safe to run again: it sends the current airflow/ folder and restarts the VM.
#
#   infra/create-airflow-vm.sh
#   infra/create-airflow-vm.sh --files-only   # only send airflow/, without a restart; GitHub Actions uses this
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -f .env ]] || { echo "No .env file. Run: cp .env.example .env, then fill it in." >&2; exit 1; }
set -a; source .env; set +a
needed=(GCP_PROJECT GCP_REGION)
[[ "${1:-}" == --files-only ]] || needed+=(SNOWFLAKE_ACCOUNT)
for name in "${needed[@]}"; do
  [[ -n "${!name:-}" ]] || { echo "$name is empty in .env" >&2; exit 1; }
done

VM=airflow-winnipeg-datafan
MACHINE_TYPE=e2-medium       # 4 GB of memory, the least Airflow recommends
ZONE=$GCP_REGION-b
NETWORK=ecommerce-net
AIRFLOW_IP=10.10.0.12
SERVICE_ACCOUNT=airflow-vm@$GCP_PROJECT.iam.gserviceaccount.com

gc() { gcloud --project "$GCP_PROJECT" --quiet "$@"; }
exists() { gc "$@" >/dev/null 2>&1; }
step() { printf '\n==> %s\n' "$*"; }
# A new service account takes a few seconds to become visible to IAM.
retry() { for _ in {1..6}; do "$@" >/dev/null && return; sleep 5; done; "$@" >/dev/null; }

files=$(mktemp)
trap 'rm -f "$files"' EXIT
tar cz --exclude __pycache__ -C airflow docker-compose.yaml dags | base64 -w0 > "$files"
FROM_FILE=startup-script=infra/airflow-vm-startup.sh,airflow-files=$files

if [[ "${1:-}" == --files-only ]]; then
  step "Send the files (the VM keeps them for its next restart too)"
  gc compute instances add-metadata "$VM" --zone "$ZONE" --metadata-from-file "$FROM_FILE"

  # The startup script puts the files in place and restarts only the containers whose settings changed. Its output stays
  # on the VM, because the logs of GitHub Actions are public.
  step "Put them in place and wait until Airflow is healthy"
  on_vm=$(cat <<'END'
set -euo pipefail
attribute() { curl -sf -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/attributes/$1"; }
for _ in {1..12}; do
  [[ "$(attribute airflow-files | sha256sum)" == "$SENT" ]] && break
  sleep 5
done
[[ "$(attribute airflow-files | sha256sum)" == "$SENT" ]] || { echo "The VM did not receive the files." >&2; exit 1; }
script=$(attribute startup-script)
sudo bash -c "exec &> /var/log/airflow-deploy.log; $script"
END
)
  if ! gc compute ssh "$VM" --zone "$ZONE" --tunnel-through-iap --ssh-key-expire-after=30m \
    --command "SENT='$(sha256sum < "$files")'; $on_vm"; then
    echo "Failed. Unless the reason is above, it is on the VM, in /var/log/airflow-deploy.log" >&2
    exit 1
  fi
  echo "Airflow is healthy. It reads changed workflows within a few minutes."
  exit 0
fi

[[ -s secrets/snowflake_airflow_key.p8 ]] || { echo "Run infra/create-snowflake-key.sh first." >&2; exit 1; }
exists compute networks describe "$NETWORK" || { echo "Run infra/create-kafka-vm.sh first." >&2; exit 1; }

step "Service account (may only read the two secrets below)"
exists iam service-accounts describe "$SERVICE_ACCOUNT" ||
  gc iam service-accounts create "${SERVICE_ACCOUNT%%@*}" --display-name "Airflow VM"

step "Snowflake key and Airflow password in Secret Manager"
gc services enable secretmanager.googleapis.com
[[ -s secrets/airflow_admin_password ]] ||
  (umask 077; openssl rand -base64 18 | tr -d '\n' | tr '+/' '-_' > secrets/airflow_admin_password)
save_secret() {   # name, file
  if ! exists secrets describe "$1"; then
    gc secrets create "$1" --replication-policy automatic --data-file "$2"
  elif [[ "$(gc secrets versions access latest --secret "$1")" != "$(cat "$2")" ]]; then
    gc secrets versions add "$1" --data-file "$2"
  fi
  retry gc secrets add-iam-policy-binding "$1" \
    --member "serviceAccount:$SERVICE_ACCOUNT" --role roles/secretmanager.secretAccessor
}
save_secret snowflake-airflow-key secrets/snowflake_airflow_key.p8
save_secret airflow-admin-password secrets/airflow_admin_password

step "Firewall: SSH through Google's authenticated tunnel only"
exists compute firewall-rules describe "$NETWORK-ssh-airflow" ||
  gc compute firewall-rules create "$NETWORK-ssh-airflow" --network "$NETWORK" \
    --allow tcp:22 --source-ranges 35.235.240.0/20 --target-tags airflow

step "VM $VM ($MACHINE_TYPE, $ZONE)"
SECRETS=projects/$GCP_PROJECT/secrets
METADATA=enable-oslogin=TRUE,snowflake-account=$SNOWFLAKE_ACCOUNT
METADATA+=,snowflake-key-secret=$SECRETS/snowflake-airflow-key,admin-password-secret=$SECRETS/airflow-admin-password
SETTINGS=(--metadata "$METADATA" --metadata-from-file "$FROM_FILE")
if exists compute instances describe "$VM" --zone "$ZONE"; then
  gc compute instances add-metadata "$VM" --zone "$ZONE" "${SETTINGS[@]}"
  gc compute instances stop "$VM" --zone "$ZONE"
  gc compute instances start "$VM" --zone "$ZONE"
else
  # It keeps a public IP address (outgoing only) because it has to reach Snowflake. The faster disk type matters:
  # Airflow loads thousands of small files when it starts.
  gc compute instances create "$VM" --zone "$ZONE" --machine-type "$MACHINE_TYPE" \
    --image-project debian-cloud --image-family debian-13 \
    --boot-disk-size 30GB --boot-disk-type pd-balanced \
    --subnet "$NETWORK" --private-network-ip "$AIRFLOW_IP" --tags airflow \
    --service-account "$SERVICE_ACCOUNT" --scopes cloud-platform "${SETTINGS[@]}"
fi

step "Wait for Airflow (the first boot downloads about 1 GB, so allow several minutes)"
for _ in {1..120}; do
  log=$(gc compute instances get-serial-port-output "$VM" --zone "$ZONE" 2>/dev/null || true)
  log=${log##*Linux version}   # this boot only
  if grep -qE 'AIRFLOW NOT READY|"startup-script" failed' <<<"$log"; then
    grep startup-script <<<"$log" | tail -60 >&2
    exit 1
  fi
  if grep "AIRFLOW READY" <<<"$log" | tail -1; then
    echo "Open it with: infra/open-airflow.sh"
    exit 0
  fi
  sleep 5
done
echo "Still not ready. See: gcloud compute instances get-serial-port-output $VM --zone $ZONE" >&2
exit 1
