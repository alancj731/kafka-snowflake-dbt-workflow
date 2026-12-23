#!/usr/bin/env bash
# Creates a VM that runs Kafka Connect, next to the Kafka VM. Reads .env. Run create-kafka-vm.sh first.
# Safe to run again: it builds a new image and restarts the VM with it.
#
#   infra/create-connect-vm.sh
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -f .env ]] || { echo "No .env file. Run: cp .env.example .env, then fill it in." >&2; exit 1; }
set -a; source .env; set +a
for name in GCP_PROJECT GCP_REGION KAFKA_BOOTSTRAP_SERVERS; do
  [[ -n "${!name:-}" ]] || { echo "$name is empty in .env" >&2; exit 1; }
done

VM=kafka-connect-winnipeg-datafan
MACHINE_TYPE=e2-small        # 2 GB of memory
ZONE=$GCP_REGION-b
NETWORK=ecommerce-net
CONNECT_IP=10.10.0.11
REPO=ecommerce-platform
SERVICE_ACCOUNT=kafka-connect@$GCP_PROJECT.iam.gserviceaccount.com
REGISTRY=$GCP_REGION-docker.pkg.dev
IMAGE=$REGISTRY/$GCP_PROJECT/$REPO/kafka-connect:$(date -u +%Y%m%d-%H%M%S)
ENGINE=$(command -v podman || command -v docker) || { echo "Install podman or docker." >&2; exit 1; }

gc() { gcloud --project "$GCP_PROJECT" --quiet "$@"; }
exists() { gc "$@" >/dev/null 2>&1; }
step() { printf '\n==> %s\n' "$*"; }
# A new service account takes a few seconds to become visible to IAM.
retry() { for _ in {1..6}; do "$@" >/dev/null && return; sleep 5; done; "$@" >/dev/null; }

exists compute networks describe "$NETWORK" || { echo "Run infra/create-kafka-vm.sh first." >&2; exit 1; }

step "Build and push the image"
gc services enable artifactregistry.googleapis.com
exists artifacts repositories describe "$REPO" --location "$GCP_REGION" ||
  gc artifacts repositories create "$REPO" --location "$GCP_REGION" --repository-format docker
"$ENGINE" build --platform linux/amd64 -t "$IMAGE" connect/
gc auth print-access-token | "$ENGINE" login -u oauth2accesstoken --password-stdin "$REGISTRY"
"$ENGINE" push -q "$IMAGE"

step "Service account (may only download images and read the Snowflake key)"
exists iam service-accounts describe "$SERVICE_ACCOUNT" ||
  gc iam service-accounts create "${SERVICE_ACCOUNT%%@*}" --display-name "Kafka Connect VM"
retry gc artifacts repositories add-iam-policy-binding "$REPO" --location "$GCP_REGION" \
  --member "serviceAccount:$SERVICE_ACCOUNT" --role roles/artifactregistry.reader

METADATA=enable-oslogin=TRUE,connect-image=$IMAGE,kafka-bootstrap-servers=$KAFKA_BOOTSTRAP_SERVERS
if [[ -s secrets/snowflake_key.p8 ]]; then
  step "Snowflake key in Secret Manager"
  SECRET=snowflake-connect-key
  key=$(grep -v -- '-----' secrets/snowflake_key.p8 | tr -d '\n')   # the connector wants only the key itself
  gc services enable secretmanager.googleapis.com
  if ! exists secrets describe "$SECRET"; then
    printf '%s' "$key" | gc secrets create "$SECRET" --replication-policy automatic --data-file -
  elif [[ "$(gc secrets versions access latest --secret "$SECRET")" != "$key" ]]; then
    printf '%s' "$key" | gc secrets versions add "$SECRET" --data-file -
  fi
  retry gc secrets add-iam-policy-binding "$SECRET" \
    --member "serviceAccount:$SERVICE_ACCOUNT" --role roles/secretmanager.secretAccessor
  METADATA+=,snowflake-key-secret=projects/$GCP_PROJECT/secrets/$SECRET
fi

step "Firewall: SSH through Google's authenticated tunnel only"
exists compute firewall-rules describe "$NETWORK-ssh-connect" ||
  gc compute firewall-rules create "$NETWORK-ssh-connect" --network "$NETWORK" \
    --allow tcp:22 --source-ranges 35.235.240.0/20 --target-tags kafka-connect

step "VM $VM ($MACHINE_TYPE, $ZONE)"
SETTINGS=(--metadata "$METADATA"
          --metadata-from-file startup-script=infra/connect-vm-startup.sh)
if exists compute instances describe "$VM" --zone "$ZONE"; then
  gc compute instances add-metadata "$VM" --zone "$ZONE" "${SETTINGS[@]}"
  gc compute instances stop "$VM" --zone "$ZONE"
  gc compute instances start "$VM" --zone "$ZONE"
else
  # It keeps a public IP address (outgoing only) because it has to reach Snowflake.
  gc compute instances create "$VM" --zone "$ZONE" --machine-type "$MACHINE_TYPE" \
    --image-project debian-cloud --image-family debian-13 \
    --boot-disk-size 20GB --boot-disk-type pd-standard \
    --subnet "$NETWORK" --private-network-ip "$CONNECT_IP" --tags kafka-connect \
    --service-account "$SERVICE_ACCOUNT" --scopes cloud-platform "${SETTINGS[@]}"
fi

step "Wait for Kafka Connect (the first boot installs Docker, so allow a few minutes)"
for _ in {1..60}; do
  log=$(gc compute instances get-serial-port-output "$VM" --zone "$ZONE" 2>/dev/null || true)
  log=${log##*Linux version}   # this boot only
  if grep -qE 'CONNECT NOT READY|"startup-script" failed' <<<"$log"; then
    grep startup-script <<<"$log" | tail -40 >&2
    exit 1
  fi
  if grep "CONNECT READY" <<<"$log" | tail -1; then exit 0; fi
  sleep 5
done
echo "Still not ready. See: gcloud compute instances get-serial-port-output $VM --zone $ZONE" >&2
exit 1
