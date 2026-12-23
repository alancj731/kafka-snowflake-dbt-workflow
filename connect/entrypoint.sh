#!/bin/sh
# Starts one Kafka Connect worker. Connectors are added through its REST API, and Connect keeps their
# settings and progress in Kafka (the connect-* topics), so this container can be replaced at any time.
#   KAFKA_BOOTSTRAP_SERVERS   required
#   KAFKA_HEAP_OPTS           about half of the memory: the connector buffers outside the Java heap
set -eu
export LOG_DIR=/tmp/logs

cat > /tmp/worker.properties <<PROPERTIES
bootstrap.servers=${KAFKA_BOOTSTRAP_SERVERS:?}
group.id=ecommerce-connect

# One broker, one worker: no copies, few partitions.
config.storage.topic=connect-configs
config.storage.replication.factor=1
offset.storage.topic=connect-offsets
offset.storage.replication.factor=1
offset.storage.partitions=1
status.storage.topic=connect-status
status.storage.replication.factor=1
status.storage.partitions=1

key.converter=org.apache.kafka.connect.storage.StringConverter
value.converter=org.apache.kafka.connect.json.JsonConverter
value.converter.schemas.enable=false

plugin.path=/opt/connect-plugins
# The REST API has no login, so it only listens on the machine itself.
listeners=http://127.0.0.1:8083

# Lets connector settings refer to a secret file: \${directory:/opt/connect-secrets:snowflake_private_key}
config.providers=directory
config.providers.directory.class=org.apache.kafka.common.config.provider.DirectoryConfigProvider
config.providers.directory.param.allowed.paths=/opt/connect-secrets
PROPERTIES

exec /opt/kafka/bin/connect-distributed.sh /tmp/worker.properties
