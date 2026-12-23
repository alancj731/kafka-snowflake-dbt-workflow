#!/usr/bin/env bash
# Installs the Kafka monitoring (Grafana Alloy) on the Kafka Connect VM. Reads .env. Safe to run again: it replaces
# the monitoring and doesn't touch Kafka Connect. Run it again if the VM is ever recreated.
#
# Before the first run: save a Grafana Cloud token that may only write metrics as secrets/grafana_metrics_token.
#
#   infra/deploy-monitoring.sh
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a
for name in GCP_PROJECT GCP_REGION KAFKA_BOOTSTRAP_SERVERS GRAFANA_METRICS_URL GRAFANA_METRICS_USER; do
  [[ -n "${!name:-}" ]] || { echo "$name is empty in .env" >&2; exit 1; }
done
[[ -s secrets/grafana_metrics_token ]] || { echo "No secrets/grafana_metrics_token" >&2; exit 1; }

# Everything travels through SSH's input, so the token never appears in a command line.
{
  printf '%s=%q\n' KAFKA "$KAFKA_BOOTSTRAP_SERVERS" URL "$GRAFANA_METRICS_URL" METRICS_USER "$GRAFANA_METRICS_USER" \
    CONFIG "$(base64 -w0 < monitoring/config.alloy)" TOKEN "$(tr -d '[:space:]' < secrets/grafana_metrics_token)"
  cat <<'REMOTE'
set -euo pipefail
IMAGE=grafana/alloy:v1.23.0
ALLOY=473   # the user inside the container
docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull -q "$IMAGE"

install -d -m 750 -o "$ALLOY" -g "$ALLOY" /etc/alloy /var/lib/alloy
base64 -d <<<"$CONFIG" > /etc/alloy/config.alloy
(umask 077; printf '%s' "$TOKEN" > /etc/alloy/token)
chown "$ALLOY:$ALLOY" /etc/alloy/token /etc/alloy/config.alloy
chmod 400 /etc/alloy/token

docker rm -f alloy >/dev/null 2>&1 || true
# The memory limit protects Kafka Connect. Its status page only listens on the VM itself.
docker run -d --name alloy --restart unless-stopped --network host --user "$ALLOY:$ALLOY" --memory 256m \
  --log-opt max-size=5m --log-opt max-file=2 \
  -v /etc/alloy:/etc/alloy:ro -v /var/lib/alloy:/var/lib/alloy \
  -e KAFKA_BOOTSTRAP_SERVERS="$KAFKA" -e GRAFANA_METRICS_URL="$URL" -e GRAFANA_METRICS_USER="$METRICS_USER" \
  "$IMAGE" run --server.http.listen-addr=127.0.0.1:12345 --storage.path=/var/lib/alloy --disable-reporting \
  /etc/alloy/config.alloy >/dev/null

METRICS=http://127.0.0.1:12345/api/v0/component/prometheus.exporter.kafka.kafka/metrics
for _ in {1..20}; do
  if curl -sf "$METRICS" | grep -q '^kafka_brokers [1-9]'; then
    echo "MONITORING READY: it can read Kafka at $KAFKA"
    exit 0
  fi
  sleep 2
done
echo "MONITORING NOT READY"
docker logs --tail 30 alloy
exit 1
REMOTE
} | gcloud compute ssh kafka-connect-winnipeg-datafan --project "$GCP_PROJECT" --zone "$GCP_REGION-b" \
  --tunnel-through-iap --quiet --ssh-key-expire-after=30m --command 'sudo bash -s'
