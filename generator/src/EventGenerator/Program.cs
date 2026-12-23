using System.Diagnostics;
using System.Text.Json.Nodes;
using Confluent.Kafka;
using EventGenerator;
using EventGenerator.Simulation;

// Exit codes: 0 = everything delivered, 1 = Kafka problem, 2 = bad arguments or settings.
// Cloud Run marks the execution as failed when the code is not 0.

GeneratorOptions options;
try
{
    options = GeneratorOptions.Parse(args, Environment.GetEnvironmentVariable, DateTime.UtcNow);
}
catch (ArgumentException ex)
{
    Log.Error(ex.Message);
    return 2;
}

if (options.Mode == Mode.Help)
{
    Console.WriteLine(GeneratorOptions.HelpText);
    return 0;
}

var kafka = new KafkaPublisher(options.Kafka);
if (options.Mode == Mode.CreateTopics)
{
    try
    {
        await kafka.CreateTopicsAsync();
        return 0;
    }
    catch (Exception ex) when (ex is KafkaException or InvalidOperationException)
    {
        Log.Error("could not create topics", ("reason", ex.Message), ("last_client_error", kafka.LastClientError));
        return 1;
    }
}

var timer = Stopwatch.StartNew();
var events = new StoreSimulator(options.Simulation).Generate(options.From, options.To);

var (failed, firstError) = (0, (string?)null);
if (options.Mode == Mode.DryRun)
{
    foreach (var e in events) Console.WriteLine(e.ToJson());
}
else
{
    try
    {
        (failed, firstError) = kafka.Publish(events);
    }
    catch (InvalidOperationException ex) // the client rejects its settings, e.g. a malformed certificate
    {
        Log.Error("invalid Kafka settings", ("reason", ex.Message));
        return 2;
    }
}

var perTopic = new JsonObject();
foreach (var topic in Topics.All) perTopic[topic] = events.Count(e => e.Topic == topic);

(string, JsonNode?)[] summary =
[
    ("window_start", options.From), ("window_end", options.To),
    ("events", events.Count), ("failed", failed), ("per_topic", perTopic),
    ("duration_ms", timer.ElapsedMilliseconds),
];
if (failed > 0)
{
    Log.Error("window not fully published", [.. summary, ("reason", firstError), ("last_client_error", kafka.LastClientError)]);
    return 1;
}
Log.Info(options.Mode == Mode.DryRun ? "dry run" : "window published", summary);
return 0;
