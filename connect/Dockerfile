# Kafka Connect with the Snowflake connector.
# Not based on apache/kafka directly: that image is Alpine, and the connector's streaming library needs glibc.
# Kafka 4.1.1 is a version Snowflake tests the connector with; it works with newer brokers.
FROM docker.io/apache/kafka:4.1.1 AS kafka

FROM docker.io/library/eclipse-temurin:21-jre
COPY --from=kafka /opt/kafka /opt/kafka

# The connector needs the three Bouncy Castle libraries to read its private key.
ADD --checksum=sha256:e73eb56494942a188841c6aac8f48b8dd795227a05252cfc36b13fe823641c8d https://repo1.maven.org/maven2/com/snowflake/snowflake-kafka-connector/4.5.0/snowflake-kafka-connector-4.5.0.jar /opt/connect-plugins/snowflake/
ADD --checksum=sha256:caa427f52062e07d0fd6c36eb7d0975dc5c3fa1376f1b611a57c6a1f9d1548d7 https://repo1.maven.org/maven2/org/bouncycastle/bc-fips/2.1.0/bc-fips-2.1.0.jar /opt/connect-plugins/snowflake/
ADD --checksum=sha256:15d8cb5b12178b20d20f2f46611a320ef2ffc25b4dcf25f6da97a44aea9b33b2 https://repo1.maven.org/maven2/org/bouncycastle/bcpkix-fips/2.1.8/bcpkix-fips-2.1.8.jar /opt/connect-plugins/snowflake/
ADD --checksum=sha256:f44904f61552c823bcc3686a24052ee3135212d547754eaa2ff6532e210103cb https://repo1.maven.org/maven2/org/bouncycastle/bcutil-fips/2.1.8/bcutil-fips-2.1.8.jar /opt/connect-plugins/snowflake/
RUN chmod -R a+rX /opt/connect-plugins && mkdir /opt/connect-secrets

COPY --chmod=755 entrypoint.sh /entrypoint.sh
USER 1000
ENTRYPOINT ["/entrypoint.sh"]
