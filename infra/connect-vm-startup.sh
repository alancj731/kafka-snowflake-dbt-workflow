#!/usr/bin/env bash
# Runs as root on the Kafka Connect VM at every boot. Installs Docker the first time, then (re)starts Connect.
# Connect keeps its settings and progress in Kafka, so nothing on this VM needs a backup.
# Progress: gcloud compute instances get-serial-port-output kafka-connect-winnipeg-datafan
set -euo pipefail

metadata() { curl -sf -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/$1"; }
IMAGE=$(metadata attributes/connect-image)
KAFKA=$(metadata attributes/kafka-bootstrap-servers)
SECRET=$(metadata attributes/snowflake-key-secret || true)   # projects/.../secrets/..., empty before Phase 2
token() { metadata service-accounts/default/token | sed -E 's/.*"access_token":"([^"]+)".*/\1/'; }

if [[ ! -f /swapfile ]]; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile
fi
swapon --show | grep -q /swapfile || swapon /swapfile

if ! command -v docker >/dev/null; then
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends docker.io docker-cli
fi

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  token | docker login -u oauth2accesstoken --password-stdin "https://${IMAGE%%/*}"
  docker pull -q "$IMAGE"
  docker logout "https://${IMAGE%%/*}"
fi

# The key for Snowflake, readable only by the user inside the container (1000).
SECRETS_DIR=/etc/kafka-connect/secrets
install -d -m 700 -o 1000 -g 1000 "$SECRETS_DIR"
if [[ -n "$SECRET" ]]; then
  curl -sf -H "Authorization: Bearer $(token)" "https://secretmanager.googleapis.com/v1/$SECRET/versions/latest:access" |
    tr -d ' \n' | sed -E 's/.*"data":"([^"]+)".*/\1/' | base64 -d > "$SECRETS_DIR/snowflake_private_key"
  chown 1000:1000 "$SECRETS_DIR/snowflake_private_key"
  chmod 400 "$SECRETS_DIR/snowflake_private_key"
fi

if docker inspect kafka-connect >/dev/null 2>&1; then
  docker stop -t 60 kafka-connect
  docker rm kafka-connect
fi
docker run -d --name kafka-connect --restart unless-stopped --network host \
  --log-opt max-size=10m --log-opt max-file=3 \
  -v "$SECRETS_DIR":/opt/connect-secrets:ro \
  -e KAFKA_BOOTSTRAP_SERVERS="$KAFKA" \
  -e KAFKA_HEAP_OPTS="-Xms256m -Xmx768m" \
  "$IMAGE"
docker image prune -af >/dev/null     # images from earlier versions

for _ in {1..60}; do
  # The REST API only answers this once the worker has joined Kafka.
  if curl -sf http://127.0.0.1:8083/connectors; then
    echo " KAFKA CONNECT READY, using Kafka at $KAFKA"
    free -m
    exit 0
  fi
  sleep 5
done
echo "KAFKA CONNECT NOT READY"
docker logs --tail 40 kafka-connect
exit 1
