#!/usr/bin/env bash
# Creates a private network and a small VM that runs Kafka. Reads .env. Safe to run again: it keeps what
# exists, including the messages, and restarts the VM to apply changes to its startup script.
#
#   infra/create-kafka-vm.sh
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -f .env ]] || { echo "No .env file. Run: cp .env.example .env, then fill it in." >&2; exit 1; }
set -a; source .env; set +a
for name in GCP_PROJECT GCP_REGION; do
  [[ -n "${!name:-}" ]] || { echo "$name is empty in .env" >&2; exit 1; }
done

VM=kafka-winnipeg-datafan
MACHINE_TYPE=e2-micro        # always free in us-east1, us-central1 and us-west1
ZONE=$GCP_REGION-b
NETWORK=ecommerce-net
SUBNET_RANGE=10.10.0.0/24    # Cloud Run joins this subnet too, and needs at least a /26
KAFKA_IP=10.10.0.10          # KAFKA_BOOTSTRAP_SERVERS in .env uses this address

gc() { gcloud --project "$GCP_PROJECT" --quiet "$@"; }
exists() { gc "$@" >/dev/null 2>&1; }
step() { printf '\n==> %s\n' "$*"; }

step "Enable APIs"
gc services enable compute.googleapis.com iap.googleapis.com

step "Private network $NETWORK"
exists compute networks describe "$NETWORK" ||
  gc compute networks create "$NETWORK" --subnet-mode custom
exists compute networks subnets describe "$NETWORK" --region "$GCP_REGION" ||
  gc compute networks subnets create "$NETWORK" --region "$GCP_REGION" \
    --network "$NETWORK" --range "$SUBNET_RANGE"

# Everything else from outside is blocked. 35.235.240.0/20 is Google's authenticated SSH tunnel (IAP).
exists compute firewall-rules describe "$NETWORK-kafka" ||
  gc compute firewall-rules create "$NETWORK-kafka" --network "$NETWORK" \
    --allow tcp:9092 --source-ranges "$SUBNET_RANGE" --target-tags kafka
exists compute firewall-rules describe "$NETWORK-ssh" ||
  gc compute firewall-rules create "$NETWORK-ssh" --network "$NETWORK" \
    --allow tcp:22 --source-ranges 35.235.240.0/20 --target-tags kafka

step "VM $VM ($MACHINE_TYPE, $ZONE)"
if exists compute instances describe "$VM" --zone "$ZONE"; then
  gc compute instances add-metadata "$VM" --zone "$ZONE" \
    --metadata-from-file startup-script=infra/kafka-vm-startup.sh
  gc compute instances stop "$VM" --zone "$ZONE"
  gc compute instances start "$VM" --zone "$ZONE"
else
  gc compute instances create "$VM" --zone "$ZONE" --machine-type "$MACHINE_TYPE" \
    --image-project debian-cloud --image-family debian-13 \
    --boot-disk-size 30GB --boot-disk-type pd-standard \
    --subnet "$NETWORK" --private-network-ip "$KAFKA_IP" --tags kafka \
    --no-service-account --no-scopes \
    --metadata enable-oslogin=TRUE \
    --metadata-from-file startup-script=infra/kafka-vm-startup.sh
fi

step "Wait for Kafka (the first boot installs Docker, so allow a few minutes)"
for _ in {1..60}; do
  log=$(gc compute instances get-serial-port-output "$VM" --zone "$ZONE" 2>/dev/null || true)
  log=${log##*Linux version}   # this boot only
  if grep -qE 'KAFKA NOT READY|"startup-script" failed' <<<"$log"; then
    grep startup-script <<<"$log" | tail -40 >&2
    exit 1
  fi
  if grep "KAFKA READY" <<<"$log" | tail -1; then exit 0; fi
  sleep 5
done
echo "Still not ready. See: gcloud compute instances get-serial-port-output $VM --zone $ZONE" >&2
exit 1
