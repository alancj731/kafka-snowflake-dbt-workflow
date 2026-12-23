#!/usr/bin/env bash
# Deploys the event generator as a Cloud Run job. Cloud Scheduler runs it at :00, :15, :30 and :45.
# Reads .env. Safe to run again: it creates what is missing and updates the rest.
#
#   infra/deploy-generator.sh
#   infra/deploy-generator.sh --image-only   # only replace the program; GitHub Actions uses this
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -f .env ]] || { echo "No .env file. Run: cp .env.example .env, then fill it in." >&2; exit 1; }
set -a; source .env; set +a
for name in GCP_PROJECT GCP_REGION KAFKA_BOOTSTRAP_SERVERS SIMULATION_START ORDERS_PER_MINUTE; do
  [[ -n "${!name:-}" ]] || { echo "$name is empty in .env" >&2; exit 1; }
done

# Kafka login: secret name -> value. The generator reads kafka-api-key from KAFKA_API_KEY, and so on.
declare -A SECRETS=()
NETWORK_FLAGS=(--clear-network)
if [[ -n "${KAFKA_API_KEY:-}" && -n "${KAFKA_API_SECRET:-}" ]]; then
  echo "Kafka login: API key (Confluent Cloud)"
  SECRETS=([kafka-api-key]=$KAFKA_API_KEY [kafka-api-secret]=$KAFKA_API_SECRET)
elif [[ -s secrets/ca.pem && -s secrets/service.cert && -s secrets/service.key ]]; then
  echo "Kafka login: client certificate (Aiven)"
  SECRETS=([kafka-ca-cert]=$(<secrets/ca.pem) [kafka-client-cert]=$(<secrets/service.cert)
           [kafka-client-key]=$(<secrets/service.key))
elif [[ "$KAFKA_BOOTSTRAP_SERVERS" == 10.* ]]; then
  echo "Kafka login: none, private network (Kafka VM)"
  NETWORK_FLAGS=(--network ecommerce-net --subnet ecommerce-net --vpc-egress private-ranges-only)
else
  echo "No Kafka login. Fill in KAFKA_API_KEY and KAFKA_API_SECRET in .env (Confluent)," >&2
  echo "or put ca.pem, service.cert and service.key in secrets/ (Aiven)." >&2
  exit 1
fi

SCHEDULE="0,15,30,45 * * * *" # on the clock: :00, :15, :30 and :45
WINDOW_MINUTES=15             # how much time each run covers: must be the gap between two runs
JOB=event-generator
REPO=ecommerce-platform
RUNTIME_SA=event-generator@$GCP_PROJECT.iam.gserviceaccount.com
SCHEDULER_SA=event-generator-scheduler@$GCP_PROJECT.iam.gserviceaccount.com
REGISTRY=$GCP_REGION-docker.pkg.dev
IMAGE=$REGISTRY/$GCP_PROJECT/$REPO/$JOB:$(date -u +%Y%m%d-%H%M%S)
ENGINE=$(command -v podman || command -v docker) || { echo "Install podman or docker." >&2; exit 1; }

gc() { gcloud --project "$GCP_PROJECT" --quiet "$@"; }
step() { printf '\n==> %s\n' "$*"; }
# A new service account takes a few seconds to become visible to IAM.
retry() { for _ in {1..6}; do "$@" >/dev/null && return; sleep 5; done; "$@" >/dev/null; }

ensure_service_account() {   # email, display name
  gc iam service-accounts describe "$1" >/dev/null 2>&1 ||
    gc iam service-accounts create "${1%%@*}" --display-name "$2"
}

ensure_secret() {            # name, value. Adds a version only when the value changed.
  if ! gc secrets describe "$1" >/dev/null 2>&1; then
    printf '%s' "$2" | gc secrets create "$1" --replication-policy automatic --data-file -
  elif [[ "$(gc secrets versions access latest --secret "$1")" != "$2" ]]; then
    printf '%s' "$2" | gc secrets versions add "$1" --data-file -
  fi
  retry gc secrets add-iam-policy-binding "$1" \
    --member "serviceAccount:$RUNTIME_SA" --role roles/secretmanager.secretAccessor
}

build_and_push() {
  step "Build and push the image"
  "$ENGINE" build --platform linux/amd64 -t "$IMAGE" generator/
  gc auth print-access-token | "$ENGINE" login -u oauth2accesstoken --password-stdin "$REGISTRY"
  "$ENGINE" push "$IMAGE"
}

# The job's settings, its login and the schedule stay as they are.
if [[ "${1:-}" == --image-only ]]; then
  previous=$(gc run jobs describe "$JOB" --region "$GCP_REGION" \
    --format 'value(spec.template.spec.template.spec.containers[0].image)')
  build_and_push
  step "Update the Cloud Run job"
  gc run jobs update "$JOB" --region "$GCP_REGION" --image "$IMAGE"
  step "Check that it starts and can reach Kafka (it creates topics that are missing, and sends no events)"
  if ! gc run jobs execute "$JOB" --region "$GCP_REGION" --args=--create-topics --wait; then
    echo "The check failed. Going back to the previous image: $previous" >&2
    gc run jobs update "$JOB" --region "$GCP_REGION" --image "$previous"
    exit 1
  fi
  exit 0
fi

step "Enable APIs"
gc services enable run.googleapis.com artifactregistry.googleapis.com \
  secretmanager.googleapis.com cloudscheduler.googleapis.com

step "Service accounts and secrets"
ensure_service_account "$RUNTIME_SA" "Event generator (runs the job)"
ensure_service_account "$SCHEDULER_SA" "Event generator scheduler (starts the job)"
secret_env=""                # e.g. KAFKA_API_KEY=kafka-api-key:latest,...
for name in "${!SECRETS[@]}"; do
  ensure_secret "$name" "${SECRETS[$name]}"
  variable=${name^^}
  secret_env+="${secret_env:+,}${variable//-/_}=$name:latest"
done
SECRET_FLAGS=(--clear-secrets)
[[ -z "$secret_env" ]] || SECRET_FLAGS=(--set-secrets "$secret_env")

gc artifacts repositories describe "$REPO" --location "$GCP_REGION" >/dev/null 2>&1 ||
  gc artifacts repositories create "$REPO" --location "$GCP_REGION" --repository-format docker
build_and_push

step "Deploy the Cloud Run job"
gc run jobs deploy "$JOB" --region "$GCP_REGION" --image "$IMAGE" \
  --service-account "$RUNTIME_SA" \
  --set-env-vars "KAFKA_BOOTSTRAP_SERVERS=$KAFKA_BOOTSTRAP_SERVERS,SIMULATION_START=$SIMULATION_START,ORDERS_PER_MINUTE=$ORDERS_PER_MINUTE,WINDOW_MINUTES=$WINDOW_MINUTES" \
  "${SECRET_FLAGS[@]}" "${NETWORK_FLAGS[@]}" \
  --cpu 1 --memory 512Mi --max-retries 1 --task-timeout 10m

step "Create the Kafka topics (this also proves the job can reach Kafka)"
gc run jobs execute "$JOB" --region "$GCP_REGION" --args=--create-topics --wait

step "Schedule it ($SCHEDULE)"
retry gc run jobs add-iam-policy-binding "$JOB" --region "$GCP_REGION" \
  --member "serviceAccount:$SCHEDULER_SA" --role roles/run.invoker
action=create
gc scheduler jobs describe "$JOB" --location "$GCP_REGION" >/dev/null 2>&1 && action=update
gc scheduler jobs "$action" http "$JOB" --location "$GCP_REGION" \
  --schedule "$SCHEDULE" --time-zone Etc/UTC \
  --uri "https://run.googleapis.com/v2/projects/$GCP_PROJECT/locations/$GCP_REGION/jobs/$JOB:run" \
  --http-method POST --oauth-service-account-email "$SCHEDULER_SA"

step "Done. Next: backfill the history since $SIMULATION_START (once)"
echo "gcloud run jobs execute $JOB --project $GCP_PROJECT --region $GCP_REGION --args=--from,$SIMULATION_START --wait"
