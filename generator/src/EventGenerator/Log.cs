using System.Text.Json.Nodes;

namespace EventGenerator;

/// <summary>
/// One JSON object per line on stderr. Cloud Logging reads <c>severity</c> and <c>message</c> and makes the
/// other fields searchable. (stdout is kept for --dry-run output.)
/// </summary>
public static class Log
{
    public static void Info(string message, params ReadOnlySpan<(string Name, JsonNode? Value)> fields) =>
        Write("INFO", message, fields);

    public static void Error(string message, params ReadOnlySpan<(string Name, JsonNode? Value)> fields) =>
        Write("ERROR", message, fields);

    private static void Write(string severity, string message, ReadOnlySpan<(string Name, JsonNode? Value)> fields)
    {
        var entry = new JsonObject { ["severity"] = severity, ["message"] = message };
        foreach (var (name, value) in fields) entry[name] = value;
        Console.Error.WriteLine(entry.ToJsonString());
    }
}
