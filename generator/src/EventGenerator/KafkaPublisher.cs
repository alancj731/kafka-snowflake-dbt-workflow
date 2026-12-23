using Confluent.Kafka;
using Confluent.Kafka.Admin;

namespace EventGenerator;

public sealed class KafkaPublisher(KafkaSettings settings)
{
    private const int Partitions = 2; // the most that Aiven's free tier allows

    /// <summary>
    /// Then the run fails. Generous, because the first connection from Cloud Run into a private network can
    /// take more than a minute.
    /// </summary>
    private static readonly TimeSpan GiveUpAfter = TimeSpan.FromMinutes(3);

    /// <summary>
    /// Latest connection-level problem, e.g. a rejected API key. The client recovers from most of these by
    /// itself, so they are only worth reporting when the run fails.
    /// </summary>
    public string? LastClientError { get; private set; }

    /// <summary>Sends every event and waits until the brokers have confirmed or rejected each one.</summary>
    /// <returns>How many events were not delivered, and the first reason.</returns>
    public (int Failed, string? FirstError) Publish(IReadOnlyCollection<StoreEvent> events)
    {
        var config = new ProducerConfig(ClientConfig())
        {
            // Retries inside the client cannot duplicate or reorder messages.
            EnableIdempotence = true,
            Acks = Acks.All,
            CompressionType = CompressionType.Lz4,
            LingerMs = 50,
            MessageTimeoutMs = (int)GiveUpAfter.TotalMilliseconds,
            // That limit includes time spent queued. A short queue keeps a large backfill from timing out
            // on a cluster that limits throughput (Aiven's free tier: 250 KiB/s).
            QueueBufferingMaxMessages = 10_000,
        };

        var confirmed = 0;
        string? firstError = null;
        void OnDelivery(DeliveryReport<string, string> report)
        {
            if (report.Error.IsError) firstError ??= report.Error.Reason;
            else confirmed++;
        }

        using var producer = new ProducerBuilder<string, string>(config)
            .SetErrorHandler((_, error) => OnClientError(error))
            .SetLogHandler((_, _) => { })
            .Build();

        foreach (var e in events)
        {
            var message = new Message<string, string> { Key = e.Key, Value = e.ToJson() };
            while (true)
            {
                try
                {
                    producer.Produce(e.Topic, message, OnDelivery);
                    break;
                }
                catch (ProduceException<string, string> ex) when (ex.Error.Code == ErrorCode.Local_QueueFull)
                {
                    producer.Poll(TimeSpan.FromMilliseconds(100)); // large backfill: let the queue drain
                }
            }
        }

        // Every message is confirmed or timed out within MessageTimeoutMs, so this returns.
        while (producer.Flush(TimeSpan.FromSeconds(5)) > 0) { }

        return (events.Count - confirmed, firstError);
    }

    public async Task CreateTopicsAsync()
    {
        using var admin = new AdminClientBuilder(ClientConfig())
            .SetErrorHandler((_, error) => OnClientError(error))
            .SetLogHandler((_, _) => { })
            .Build();
        foreach (var topic in Topics.All)
        {
            try
            {
                // Replication factor -1 = the cluster's default (3 on Confluent Cloud, 1 on the local broker).
                await admin.CreateTopicsAsync(
                    [new TopicSpecification { Name = topic, NumPartitions = Partitions, ReplicationFactor = -1 }],
                    new CreateTopicsOptions { RequestTimeout = GiveUpAfter });
                Log.Info("topic created", ("topic", topic), ("partitions", Partitions));
            }
            catch (CreateTopicsException ex) when (ex.Results[0].Error.Code == ErrorCode.TopicAlreadyExists)
            {
                Log.Info("topic already exists", ("topic", topic));
            }
        }
    }

    private void OnClientError(Error error)
    {
        // "All brokers down" only ever follows the error that explains it.
        if (error.Code != ErrorCode.Local_AllBrokersDown) LastClientError = error.Reason;
    }

    private ClientConfig ClientConfig()
    {
        var config = new ClientConfig
        {
            BootstrapServers = settings.BootstrapServers,
            ClientId = "event-generator",
            // Cloud Run has no IPv6 by default; trying it would hide the real cause of a failed connection.
            BrokerAddressFamily = BrokerAddressFamily.V4,
        };
        if (settings.ApiKey is not null)
        {
            config.SecurityProtocol = SecurityProtocol.SaslSsl;
            config.SaslMechanism = SaslMechanism.Plain;
            config.SaslUsername = settings.ApiKey;
            config.SaslPassword = settings.ApiSecret;
        }
        else if (settings.ClientCert is not null)
        {
            config.SecurityProtocol = SecurityProtocol.Ssl;
            config.SslCaPem = settings.CaCert;
            config.SslCertificatePem = settings.ClientCert;
            config.SslKeyPem = settings.ClientKey;
        }
        return config;
    }
}
