#!/usr/bin/env bash
# Runs as root on the Kafka VM at every boot. Installs Docker the first time, then (re)starts Kafka.
# Messages live in /var/lib/kafka/data on the VM's disk, so they survive restarts and upgrades.
# Progress: gcloud compute instances get-serial-port-output kafka-winnipeg-datafan
set -euo pipefail

IP=$(curl -sf -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/ip)

# 1 GB of memory is tight, so give the system some room for peaks.
if [[ ! -f /swapfile ]]; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile
fi
swapon --show | grep -q /swapfile || swapon /swapfile

if ! command -v docker >/dev/null; then
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends docker.io docker-cli
fi

# 1000 = the user inside the Kafka image. Mount exactly this folder: the image declares it as a volume, so
# mounting only its parent would put the messages in a throwaway volume that is lost at the next boot.
install -d -o 1000 -g 1000 /var/lib/kafka/data
if docker inspect kafka >/dev/null 2>&1; then # recreate it, so edits to this script take effect
  docker stop -t 60 kafka
  docker rm kafka
fi
docker run -d --name kafka --restart unless-stopped --network host \
  --log-opt max-size=10m --log-opt max-file=3 \
  -v /var/lib/kafka/data:/var/lib/kafka/data \
  -e KAFKA_HEAP_OPTS="-Xms320m -Xmx320m" \
  -e KAFKA_NODE_ID=1 \
  -e KAFKA_PROCESS_ROLES=broker,controller \
  -e KAFKA_LISTENERS="PLAINTEXT://$IP:9092,CONTROLLER://127.0.0.1:9093" \
  -e KAFKA_ADVERTISED_LISTENERS="PLAINTEXT://$IP:9092" \
  -e KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER \
  -e KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT \
  -e KAFKA_CONTROLLER_QUORUM_VOTERS=1@127.0.0.1:9093 \
  -e KAFKA_LOG_DIRS=/var/lib/kafka/data \
  -e KAFKA_AUTO_CREATE_TOPICS_ENABLE=false \
  -e KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1 \
  -e KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1 \
  -e KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1 \
  apache/kafka:4.4.0

for _ in {1..60}; do
  if docker exec -e KAFKA_HEAP_OPTS=-Xmx128m kafka \
       /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$IP:9092" --list; then
    echo "KAFKA READY on $IP:9092"
    free -m
    exit 0
  fi
  sleep 5
done
echo "KAFKA NOT READY"
docker logs --tail 40 kafka
exit 1
