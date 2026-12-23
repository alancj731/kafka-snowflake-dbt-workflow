using System.Globalization;
using EventGenerator.Simulation;

namespace EventGenerator;

public enum Mode { Publish, DryRun, CreateTopics, Help }

/// <summary>API key: Confluent Cloud. Certificates (PEM text): Aiven. Neither: a local broker without TLS.</summary>
public sealed record KafkaSettings(
    string BootstrapServers, string? ApiKey = null, string? ApiSecret = null,
    string? CaCert = null, string? ClientCert = null, string? ClientKey = null);

public sealed record GeneratorOptions(
    Mode Mode, DateTime From, DateTime To, SimulationSettings Simulation, KafkaSettings Kafka)
{
    public const string HelpText = """
        Generates e-commerce events and publishes them to Kafka, then exits.

        usage: EventGenerator [--from TIME [--to TIME]] [--dry-run]
               EventGenerator --create-topics

          (no arguments)    the last complete window, e.g. a run at 12:03 sends 11:50-12:00
          --from, --to      backfill: every event in [from, to). UTC, e.g. 2026-12-01T00:00:00Z
                            --to defaults to the end of the last complete window
          --dry-run         print the events as JSON lines instead of sending them (no Kafka needed)
          --create-topics   create the four topics if they do not exist, then exit

        environment:
          KAFKA_BOOTSTRAP_SERVERS   default localhost:9092
          KAFKA_API_KEY, KAFKA_API_SECRET
                                    log in with an API key (Confluent Cloud)
          KAFKA_CA_CERT, KAFKA_CLIENT_CERT, KAFKA_CLIENT_KEY
                                    log in with a client certificate, as PEM text (Aiven)
          SIMULATION_START          required: when the store opened, UTC. Do not change it later
          WINDOW_MINUTES            default 10; must match the schedule
          ORDERS_PER_MINUTE         average, default 2 (max 20). Do not change it later
          SIMULATION_SEED           default 42. Do not change it later
        """;

    /// <exception cref="ArgumentException">Any argument or variable is invalid.</exception>
    public static GeneratorOptions Parse(string[] args, Func<string, string?> env, DateTime utcNow)
    {
        var mode = Mode.Publish;
        DateTime? from = null, to = null;

        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--dry-run": mode = Mode.DryRun; break;
                case "--create-topics": mode = Mode.CreateTopics; break;
                case "--help" or "-h": mode = Mode.Help; break;
                case "--from": from = ParseTime("--from", Next(args, ref i)); break;
                case "--to": to = ParseTime("--to", Next(args, ref i)); break;
                default: throw new ArgumentException($"Unknown argument '{args[i]}'. Try --help.");
            }
        }

        string? Variable(string name) => env(name) is { Length: > 0 } value ? value : null;

        var kafka = new KafkaSettings(
            Variable("KAFKA_BOOTSTRAP_SERVERS") ?? "localhost:9092",
            Variable("KAFKA_API_KEY"), Variable("KAFKA_API_SECRET"),
            Variable("KAFKA_CA_CERT"), Variable("KAFKA_CLIENT_CERT"), Variable("KAFKA_CLIENT_KEY"));
        var keyParts = new[] { kafka.ApiKey, kafka.ApiSecret }.Count(v => v is not null);
        var certParts = new[] { kafka.CaCert, kafka.ClientCert, kafka.ClientKey }.Count(v => v is not null);
        if ((keyParts, certParts) is not ((0, 0) or (2, 0) or (0, 3)))
            throw new ArgumentException(
                "Set KAFKA_API_KEY and KAFKA_API_SECRET, or all of KAFKA_CA_CERT, KAFKA_CLIENT_CERT and KAFKA_CLIENT_KEY, or none of them.");

        // These modes need no simulation settings.
        if (mode is Mode.CreateTopics or Mode.Help)
            return new GeneratorOptions(mode, default, default, new SimulationSettings(default, 0, 0), kafka);

        var start = ParseTime("SIMULATION_START", Variable("SIMULATION_START")
            ?? throw new ArgumentException("SIMULATION_START is not set, e.g. 2026-12-01T00:00:00Z."));
        if (start < StoreSimulator.Epoch || start.Ticks % TimeSpan.TicksPerMinute != 0)
            throw new ArgumentException($"SIMULATION_START must be a whole minute, {StoreSimulator.Epoch:u} or later.");

        var ordersPerMinute = ParseNumber("ORDERS_PER_MINUTE", Variable("ORDERS_PER_MINUTE") ?? "2");
        if (ordersPerMinute is <= 0 or > StoreSimulator.MaxOrdersPerMinute)
            throw new ArgumentException($"ORDERS_PER_MINUTE must be above 0 and at most {StoreSimulator.MaxOrdersPerMinute}.");

        var windowMinutes = ParseNumber("WINDOW_MINUTES", Variable("WINDOW_MINUTES") ?? "10");
        if (windowMinutes < 1 || windowMinutes != Math.Floor(windowMinutes))
            throw new ArgumentException("WINDOW_MINUTES must be a whole number, 1 or more.");
        var seed = (long)ParseNumber("SIMULATION_SEED", Variable("SIMULATION_SEED") ?? "42");

        if (to is not null && from is null)
            throw new ArgumentException("--to needs --from.");

        var window = TimeSpan.FromMinutes(windowMinutes);
        var windowEnd = new DateTime(utcNow.Ticks - utcNow.Ticks % window.Ticks, DateTimeKind.Utc);
        var rangeTo = to ?? windowEnd;
        var rangeFrom = from ?? windowEnd - window;
        if (rangeFrom >= rangeTo)
            throw new ArgumentException($"--from ({rangeFrom:u}) must be before --to ({rangeTo:u}).");
        if (rangeTo > utcNow)
            throw new ArgumentException("--to is in the future: scheduled runs would send those events again.");

        return new GeneratorOptions(
            mode, rangeFrom, rangeTo, new SimulationSettings(start, ordersPerMinute, seed), kafka);
    }

    private static string Next(string[] args, ref int i) =>
        ++i < args.Length ? args[i] : throw new ArgumentException($"{args[i - 1]} needs a value.");

    private static DateTime ParseTime(string name, string value) =>
        DateTime.TryParse(value, CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var time)
            ? time
            : throw new ArgumentException($"{name}: '{value}' is not a time, e.g. 2026-12-01T00:00:00Z.");

    private static double ParseNumber(string name, string value) =>
        double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out var number)
            ? number
            : throw new ArgumentException($"{name}: '{value}' is not a number.");
}
